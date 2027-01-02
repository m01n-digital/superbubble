// Private loopback adapter. Only PCM16 mono WAV from Superbubble, no file paths.
#include "transcribe.h"
#include "transcribe/vad.h"
#include "server/httplib.h"
#include "json.hpp"
#include <algorithm>
#include <csignal>
#include <memory>
#include <vector>

using Json = nlohmann::json;
static constexpr int rate = 16000;

static bool decode(const std::string &wav, std::vector<float> &pcm) {
    auto u16 = [&](size_t i) { uint16_t x; memcpy(&x, wav.data()+i, 2); return x; };
    auto u32 = [&](size_t i) { uint32_t x; memcpy(&x, wav.data()+i, 4); return x; };
    if (wav.size() < 12 || wav.compare(0,4,"RIFF") || wav.compare(8,4,"WAVE")) return false;
    bool valid = false;
    for (size_t i=12; i+8<=wav.size();) {
        const size_t n = u32(i+4), p = i+8;
        if (n > wav.size()-p) return false;
        if (!wav.compare(i,4,"fmt "))
            valid = n>=16 && u16(p)==1 && u16(p+2)==1 && u32(p+4)==rate && u16(p+14)==16;
        if (!wav.compare(i,4,"data")) {
            if (!valid || n%2) return false;
            pcm.reserve(n/2);
            for (size_t j=p; j<p+n; j+=2) pcm.push_back(int16_t(u16(j))/32768.f);
            return true;
        }
        i = p+n+(n%2);
    }
    return false;
}

// A long pause can end decoding early. Split in the middle of the pause.
// Never discard samples on a VAD decision: quiet speech can be below threshold.
static std::vector<int> boundaries(transcribe_vad_session *vad, const std::vector<float> &pcm) {
    const int n = int(pcm.size());
    std::vector<int> ends;
    transcribe_vad_params p;
    transcribe_vad_params_init(&p);
    p.threshold = 0.35;
    p.min_speech_ms = 100;
    p.min_silence_ms = 450;
    transcribe_vad_result r;
    transcribe_vad_result_init(&r);
    if (n > 4*rate && transcribe_vad_run(vad,pcm.data(),n,&p)==TRANSCRIBE_OK &&
        transcribe_vad_get_result(vad,&r)==TRANSCRIBE_OK) {
        int last = 0;
        for (int i=0; i<r.n_segments; ++i) {
            transcribe_vad_segment s;
            transcribe_vad_segment_init(&s);
            if (transcribe_vad_get_segment(vad,i,&s)!=TRANSCRIBE_OK) break;
            if (i && s.start_sample-last >= 4*rate) ends.push_back((last+s.start_sample)/2);
            last = int(s.end_sample);
        }
    }
    if (n) ends.push_back(n);
    return ends;
}

static bool cancelled(void *ptr) {
    return static_cast<const httplib::Request *>(ptr)->is_connection_closed();
}

static int recognize(transcribe_session *asr, transcribe_vad_session *vad,
                      const std::vector<float> &pcm, const std::string &language, bool verbose, Json &out) {
    transcribe_run_params p;
    transcribe_run_params_init(&p);
    if (language!="auto") p.language = language.c_str();
    p.transcript_style = TRANSCRIBE_TRANSCRIPT_STYLE_VERBATIM;
    p.timestamps = verbose ? TRANSCRIBE_TIMESTAMPS_WORD : TRANSCRIBE_TIMESTAMPS_NONE;
    std::string full;
    Json segments = Json::array();
    // Retry a truncated span once in shorter pieces. Only complete results
    // may be pasted. Preserve the other passages for History on failure.
    bool incomplete = false;
    struct Span { int start, end; bool retry; };
    std::vector<Span> pending;
    int start = 0;
    for (int end : boundaries(vad, pcm)) {
        pending.push_back({start, end, false});
        start = end;
    }
    std::reverse(pending.begin(), pending.end());
    while (!pending.empty()) {
        const auto [offset, end, retry] = pending.back();
        pending.pop_back();
        const auto status = transcribe_run(asr, pcm.data()+offset, end-offset, &p);
        if (status == TRANSCRIBE_ERR_OUTPUT_TRUNCATED && !retry && end-offset >= 3*rate) {
            // At least one second per piece. No overlap or discarded samples.
            const int third = (end-offset)/3;
            pending.push_back({end-third, end, true});
            pending.push_back({offset+third, end-third, true});
            pending.push_back({offset, offset+third, true});
            continue;
        }
        if (status != TRANSCRIBE_OK && status != TRANSCRIBE_ERR_OUTPUT_TRUNCATED) return 500;
        const char *raw = transcribe_full_text(asr);
        if (status == TRANSCRIBE_ERR_OUTPUT_TRUNCATED || (retry && (!raw || !*raw))) {
            incomplete = true;
            full += full.empty() ? "[…]" : " […]";
            continue;
        }
        if (!raw || !*raw) continue;
        const std::string text = raw;
        const std::string prefix = full.empty() ? "" : " ";
        full += prefix + text;
        if (!verbose) continue;
        // The API returns words without spaces. Recover separators from the exact
        // transcript, including punctuation and scripts without word spaces.
        Json words = Json::array();
        size_t pos = 0;
        for (int i=0; i<transcribe_n_words(asr); ++i) {
            transcribe_word w;
            transcribe_word_init(&w);
            if (transcribe_get_word(asr,i,&w)!=TRANSCRIBE_OK || !w.text) return 500;
            const size_t found = text.find(w.text,pos);
            if (found==std::string::npos) { words.clear(); break; }
            const size_t next = found+strlen(w.text);
            const double base = double(offset)/rate;
            words.push_back({{"word",(i==0 ? prefix : "")+text.substr(pos,next-pos)},
                             {"start",base+w.t0_ms/1000.0},{"end",base+w.t1_ms/1000.0}});
            pos = next;
        }
        if (!words.empty() && pos<text.size()) words.back()["word"].get_ref<std::string &>() += text.substr(pos);
        segments.push_back({{"text",prefix+text},{"words",std::move(words)},
                            {"start",double(offset)/rate},{"end",double(end)/rate}});
    }
    if (incomplete) {
        out["partial"] = full;
        return 422;
    }
    out["text"] = full;
    if (verbose) out["segments"] = std::move(segments);
    return 200;
}

int main(int argc, char **argv) {
    std::signal(SIGPIPE,SIG_IGN);
    std::map<std::string,std::string> args;
    for (int i=1;i+1<argc;i+=2) args[argv[i]]=argv[i+1];
    const char *secret = std::getenv("SUPERBUBBLE_SESSION");
    if (!secret || !*secret || args["--host"]!="127.0.0.1") return 64;
    const std::string key(secret);
    const int port = atoi(args["--port"].c_str());
    if (port<1024 || port>65535) return 64;
    transcribe_model_load_params load;
    transcribe_model_load_params_init(&load);
    load.backend = TRANSCRIBE_BACKEND_CPU;
    transcribe_model *vm = nullptr;
    if (transcribe_model_load_file(args["-vm"].c_str(),&load,&vm)!=TRANSCRIBE_OK) return 1;
    std::unique_ptr<transcribe_model,decltype(&transcribe_model_free)> model(vm,transcribe_model_free);
    transcribe_vad_session *vs = nullptr;
    if (transcribe_vad_session_init(vm,nullptr,&vs)!=TRANSCRIBE_OK) return 2;
    std::unique_ptr<transcribe_vad_session,decltype(&transcribe_vad_session_free)> vad(vs,transcribe_vad_session_free);
    load.backend = TRANSCRIBE_BACKEND_METAL;
    transcribe_session_params sp;
    transcribe_session_params_init(&sp);
    sp.n_threads = 8;
    transcribe_session *asr = nullptr;
    if (transcribe_open(args["-m"].c_str(),&load,&sp,&asr)!=TRANSCRIBE_OK) return 3;
    std::unique_ptr<transcribe_session,decltype(&transcribe_close)> session(asr,transcribe_close);

    httplib::Server server;
    server.new_task_queue = []{ return new httplib::ThreadPool(1,4); };
    server.set_keep_alive_max_count(1);
    server.set_payload_max_length(256*1024*1024);
    server.Get("/",[&](const httplib::Request &, httplib::Response &res){
        res.set_header("X-Superbubble-Session",key);
        res.set_content("ready","text/plain");
    });
    server.Post("/inference",[&](const httplib::Request &req, httplib::Response &res){
        if (req.has_header("Origin") || req.get_header_value("X-Superbubble-Session")!=key) {
            res.status=403; return;
        }
        std::vector<float> pcm;
        if (!req.has_file("file") || !decode(req.get_file_value("file").content,pcm)) {
            res.status=400; return;
        }
        Json out;
        transcribe_set_abort_callback(asr,cancelled,const_cast<httplib::Request *>(&req));
        const int status = recognize(asr,vs,pcm,req.get_file_value("language").content,
                                  req.get_file_value("response_format").content=="verbose_json",out);
        transcribe_set_abort_callback(asr,nullptr,nullptr);
        res.status = status;
        if (status == 500) return;
        res.set_content(out.dump(),"application/json");
    });
    return server.listen("127.0.0.1",port) ? 0 : 4;
}
