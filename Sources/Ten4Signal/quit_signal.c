// The quit-signal handler lives in C so that it stays async-signal-safe in every build: it only
// reads a sig_atomic_t and calls write(2). Swift would add runtime calls (exclusivity checks) in debug.
#include "Ten4Signal.h"

#include <errno.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>

static volatile sig_atomic_t quit_pipe_fd = -1;

static void on_quit_signal(int sig, siginfo_t *info, void *context) {
    (void)context;
    int saved = errno;
    struct ten4_quit_message msg;
    msg.signal = sig;
    msg.pid = info ? info->si_pid : 0;
    msg.uid = info ? info->si_uid : 0;
    int fd = quit_pipe_fd;
    // Non-blocking: if the reader is already busy and the pipe is full, this signal is simply dropped.
    if (fd >= 0) (void)write(fd, &msg, sizeof msg);
    errno = saved;
}

int ten4_install_quit_handler(int write_fd, const int *signals, int count) {
    quit_pipe_fd = write_fd;
    struct sigaction action;
    memset(&action, 0, sizeof action);
    action.sa_sigaction = on_quit_signal;
    action.sa_flags = SA_SIGINFO | SA_RESTART;
    sigemptyset(&action.sa_mask);
    for (int i = 0; i < count; i++) sigaddset(&action.sa_mask, signals[i]);
    int installed = 0;
    for (int i = 0; i < count; i++) {
        struct sigaction old;
        if (sigaction(signals[i], NULL, &old) != 0) continue;
        if (!(old.sa_flags & SA_SIGINFO) && old.sa_handler == SIG_IGN) continue;
        if (sigaction(signals[i], &action, NULL) == 0) installed++;
    }
    return installed;
}
