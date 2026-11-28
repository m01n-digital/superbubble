// Isolierter HTTP-Listener für den Darwin-Orphan-Test. Kein Modell und keine Audiodaten.
#include <arpa/inet.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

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
    while (kill(atoi(owner), 0) == 0) {
        fd_set readers;
        FD_ZERO(&readers);
        FD_SET(server, &readers);
        struct timeval timeout = {.tv_usec = 100000};
        if (select(server + 1, &readers, NULL, NULL, &timeout) <= 0) continue;
        int fd = accept(server, NULL, NULL);
        if (fd < 0) continue;
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        char request[1024];
        if (read(fd, request, sizeof(request)) > 0) {
            char body[32];
            int length = snprintf(body, sizeof(body), "%d", getpid());
            dprintf(fd, "HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", length, body);
        }
        close(fd);
    }
    return 0;
}
