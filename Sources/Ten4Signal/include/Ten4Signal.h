#ifndef TEN4_SIGNAL_H
#define TEN4_SIGNAL_H

#include <stdint.h>

/// What the quit-signal handler writes to the pipe: one fixed-size record, well under PIPE_BUF.
struct ten4_quit_message {
    int32_t signal;
    int32_t pid;
    uint32_t uid;
};

/// Installs the quit-signal handler (SA_SIGINFO | SA_RESTART) for each signal in `signals`, except
/// those currently ignored (so `nohup` keeps working). The handler writes one ten4_quit_message to
/// `write_fd`, which should be non-blocking. Returns how many signals got the handler.
int ten4_install_quit_handler(int write_fd, const int *signals, int count);

#endif
