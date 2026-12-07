/* Project-owned tcpser lifecycle, MIT-licensed. Linux x86-64 only. */
#define _GNU_SOURCE
#include "modem_process.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

int c64_modem_spawn(const char *binary, int *pid)
{
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, pair) < 0) {
        return -1;
    }
    pid_t parent = getpid();
    pid_t child = fork();
    if (child == 0) {
        /* Die with the host, including abrupt startup failure. Check the
         * race where the parent exits before PDEATHSIG is installed. */
        if (prctl(PR_SET_PDEATHSIG, SIGKILL) < 0 || getppid() != parent) {
            _exit(127);
        }
        if (dup2(pair[1], STDIN_FILENO) < 0 ||
            dup2(pair[1], STDOUT_FILENO) < 0) {
            _exit(127);
        }
        int nullfd = open("/dev/null", O_WRONLY);
        if (nullfd < 0 || dup2(nullfd, STDERR_FILENO) < 0) _exit(127);
        /* Do not inherit host sockets, disk locks, logs, or credentials.
         * Socket stdin works with tcpser's recv()-based IP232 stdio mode. */
        if (syscall(SYS_close_range, 3u, ~0u, 0u) < 0) _exit(127);
        char *const argv[] = {
            (char *)binary, "-v", "-", "-p", "127.0.0.1:0",
            "-s", "1200", "-l", "0", NULL
        };
        char *const env[] = { NULL };
        execve(binary, argv, env);
        _exit(127);
    }
    close(pair[1]);
    if (child < 0) {
        close(pair[0]);
        return -1;
    }
    *pid = child;
    if (fcntl(pair[0], F_SETFL, O_NONBLOCK) < 0) {
        close(pair[0]);
        c64_modem_stop(child);
        return -1;
    }
    return pair[0];
}

int c64_modem_poll(int pid)
{
    int status;
    pid_t result = waitpid(pid, &status, WNOHANG);
    if (result == 0) return 0;
    if (result == pid) return 1;
    if (errno == EINTR) return 0;
    return -1;
}

void c64_modem_stop(int pid)
{
    /* Do not signal a reaped PID that could already belong to someone else. */
    if (c64_modem_poll(pid) != 0) return;
    kill(pid, SIGTERM);
    for (int i = 0; i < 50; ++i) {
        if (c64_modem_poll(pid) != 0) return;
        usleep(10000);
    }
    kill(pid, SIGKILL);
    while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
}
