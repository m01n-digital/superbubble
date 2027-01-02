// Isolierter HTTP-Listener für den Darwin-Orphan-Test. Kein Modell und keine Audiodaten.
//
// Mit WHISPER_TEST_SCRIPT=<Ordner> spielt er zusätzlich die Engine für `POST /inference` nach (Zweitlauf-Prüfung):
// Die n-te Anfrage (n ab 1) wird ohne die Audiodaten als <Ordner>/request-<n>.txt abgelegt, dann antwortet er mit
//   <Ordner>/reply-<n>.delay   optional: Wartezeit in Millisekunden vor der Antwort
//   <Ordner>/reply-<n>.stderr  optional: Zeilen für stderr (VAD-Zuordnung der Engine); {FILE} = Dateiname der Anfrage
//   <Ordner>/reply-<n>.json    Antwort mit HTTP 200, alternativ .partial mit HTTP 422, sonst HTTP 500
#include <arpa/inet.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static double now_seconds(void) {
    struct timeval t;
    gettimeofday(&t, NULL);
    return (double)t.tv_sec + (double)t.tv_usec / 1e6;
}

// Erstes Vorkommen von `needle` in den ersten `length` Bytes (der Anfragetext kann Nullbytes enthalten).
static char *find(char *hay, size_t length, const char *needle) {
    size_t n = strlen(needle);
    for (size_t i = 0; n > 0 && i + n <= length; ++i)
        if (!memcmp(hay + i, needle, n)) return hay + i;
    return NULL;
}

// Liest eine Skriptdatei vollständig; NULL, wenn es sie nicht gibt. Der Aufrufer gibt den Puffer frei.
static char *slurp(const char *dir, int n, const char *suffix, size_t *length) {
    char path[2048];
    snprintf(path, sizeof(path), "%s/reply-%d.%s", dir, n, suffix);
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *data = size >= 0 ? malloc((size_t)size + 1) : NULL;
    if (data) {
        *length = fread(data, 1, (size_t)size, f);
        data[*length] = 0;
    }
    fclose(f);
    return data;
}

// Beantwortet die n-te `/inference`-Anfrage nach Skript. `request` umfasst Kopfzeilen und Rumpf (`length` Bytes).
static void inference(int fd, const char *dir, int n, char *request, size_t length) {
    char *body = find(request, length, "\r\n\r\n");
    body = body ? body + 4 : request + length;
    size_t body_length = length - (size_t)(body - request);
    // Formularfelder und Kopf des Datei-Teils festhalten, die Audiodaten selbst nicht.
    char *file_part = find(body, body_length, "filename=\"");
    char *audio = file_part ? find(file_part, body_length - (size_t)(file_part - body), "\r\n\r\n") : NULL;
    char name[512] = "";
    if (file_part) {
        char *start = file_part + strlen("filename=\""), *end = memchr(start, '"', body_length - (size_t)(start - body));
        if (end && (size_t)(end - start) < sizeof(name)) { memcpy(name, start, (size_t)(end - start)); name[end - start] = 0; }
    }
    char path[2048], temporary[2048];
    snprintf(path, sizeof(path), "%s/request-%d.txt", dir, n);
    snprintf(temporary, sizeof(temporary), "%s/request-%d.tmp", dir, n);
    FILE *out = fopen(temporary, "wb");
    if (out) {
        fwrite(body, 1, audio ? (size_t)(audio - body) : body_length, out);
        fclose(out);
        rename(temporary, path); // erst vollständig sichtbar
    }
    size_t size = 0;
    char *delay = slurp(dir, n, "delay", &size);
    if (delay) { usleep((useconds_t)atoi(delay) * 1000); free(delay); }
    char *trace = slurp(dir, n, "stderr", &size);
    if (trace) {
        // Wie die Engine: die VAD-Zeilen stehen auf stderr, bevor die HTTP-Antwort kommt.
        for (char *rest = trace, *hit; ; rest = hit + 6) {
            hit = strstr(rest, "{FILE}");
            fwrite(rest, 1, hit ? (size_t)(hit - rest) : strlen(rest), stderr);
            if (!hit) break;
            fputs(name, stderr);
        }
        fflush(stderr);
        free(trace);
    }
    char *reply = slurp(dir, n, "json", &size);
    const char *status = reply ? "200 OK" : "422 Unprocessable Entity";
    if (!reply) reply = slurp(dir, n, "partial", &size);
    if (reply) {
        dprintf(fd, "HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %zu\r\nConnection: close\r\n\r\n", status, size);
        for (size_t sent = 0; sent < size; ) {
            ssize_t count = write(fd, reply + sent, size - sent);
            if (count <= 0) break;
            sent += (size_t)count;
        }
        free(reply);
    } else {
        dprintf(fd, "HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    }
}

int main(int argc, char **argv) {
    const char *marker = NULL, *host = NULL, *port = NULL;
    for (int i = 1; i + 1 < argc; ++i) {
        if (!strcmp(argv[i], "--detach")) marker = argv[++i];
        else if (!strcmp(argv[i], "--host")) host = argv[++i];
        else if (!strcmp(argv[i], "--port")) port = argv[++i];
    }
    const char *owner = getenv("WHISPER_TEST_OWNER");
    if (!host || strcmp(host, "127.0.0.1") || !port || !owner || atoi(owner) <= 1) return 2;
    int number = atoi(port);
    if (number < 18979 || number > 18989) return 2;
    if (marker) {
        pid_t child = fork();
        if (child != 0) return child < 0;
        if (setsid() < 0) return 3;
        child = fork();
        if (child != 0) _exit(child < 0);
    }
    signal(SIGALRM, SIG_DFL);
    // Nur Prüfung von shutdownAndWait: SIGTERM ignorieren (dann hilft nur das SIGKILL an die eigene PID).
    signal(SIGTERM, getenv("WHISPER_TEST_IGNORE_TERM") ? SIG_IGN : SIG_DFL);
    signal(SIGPIPE, SIG_IGN);
    sigset_t mask;
    sigemptyset(&mask);
    sigprocmask(SIG_SETMASK, &mask, NULL);
    alarm(30); // Auch bei hart beendetem Prüfprogramm läuft kein Listener dauerhaft weiter.
    int server = socket(AF_INET, SOCK_STREAM, 0), reuse = 1;
    struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET,
                                  .sin_port = htons(number), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    if (server < 0 || setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse)) ||
        bind(server, (struct sockaddr *)&address, sizeof(address)) || listen(server, 16)) return 4;
    if (marker) {
        while (getppid() != 1) usleep(1000);
        FILE *f = fopen(marker, "wx");
        if (!f) return 5;
        fprintf(f, "%d\n", getpid());
        fclose(f);
    }
    const char *script = getenv("WHISPER_TEST_SCRIPT");
    int inferences = 0;
    while (kill(atoi(owner), 0) == 0) {
        fd_set readers;
        FD_ZERO(&readers);
        FD_SET(server, &readers);
        struct timeval timeout = {.tv_usec = 100000};
        if (select(server + 1, &readers, NULL, NULL, &timeout) <= 0) continue;
        int fd = accept(server, NULL, NULL);
        if (fd < 0) continue;
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        if (!script) {
            char request[1024];
            if (read(fd, request, sizeof(request)) > 0) {
                char body[32];
                int length = snprintf(body, sizeof(body), "%d", getpid());
                dprintf(fd, "HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", length, body);
            }
            close(fd);
            continue;
        }
        alarm(30); // Skript-Betrieb: 30 s ab der letzten Anfrage.
        // Ganze Anfrage lesen (Kopfzeilen plus Content-Length Bytes), höchstens 5 s lang.
        size_t capacity = 1 << 16, length = 0, expected = 0;
        char *request = malloc(capacity);
        double deadline = now_seconds() + 5;
        while (request && now_seconds() < deadline) {
            if (length == capacity) {
                char *grown = realloc(request, capacity *= 2);
                if (!grown) break;
                request = grown;
            }
            ssize_t count = read(fd, request + length, capacity - length);
            if (count == 0) break;
            if (count < 0) { if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) continue; break; }
            length += (size_t)count;
            char *end = find(request, length, "\r\n\r\n");
            if (!end) continue;
            if (!expected) {
                char *field = find(request, (size_t)(end - request), "Content-Length:");
                expected = (size_t)(end + 4 - request) + (field ? (size_t)atol(field + strlen("Content-Length:")) : 0);
            }
            if (length >= expected) break;
        }
        if (request && length > 0) {
            if (expected && length >= expected && !strncmp(request, "POST /inference", strlen("POST /inference"))) {
                inference(fd, script, ++inferences, request, length);
            } else {
                char body[32];
                int size = snprintf(body, sizeof(body), "%d", getpid());
                dprintf(fd, "HTTP/1.1 200 OK\r\nContent-Length: %d\r\n", size);
                const char *session = getenv("SUPERBUBBLE_SESSION");
                if (session) dprintf(fd, "X-Superbubble-Session: %s\r\n", session);
                dprintf(fd, "Connection: close\r\n\r\n%s", body);
            }
        }
        free(request);
        close(fd);
    }
    return 0;
}
