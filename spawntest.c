// Temporary diagnostic for the tethering/dnsmasq breakage.
// Replicates system/netd/server/TetherController.cpp::startTethering()'s
// posix_spawn call (pipe on stdin, POSIX_SPAWN_USEVFORK|CLOEXEC_DEFAULT,
// empty env) so the exec failure can be observed from a normal shell.
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char** argv) {
    const char* path = (argc > 1) ? argv[1] : "/system/bin/dnsmasq.real";
    int p[2];
    if (pipe2(p, O_CLOEXEC) != 0) {
        printf("pipe2 failed: %s\n", strerror(errno));
        return 1;
    }
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    int r = posix_spawn_file_actions_adddup2(&fa, p[0], STDIN_FILENO);
    printf("adddup2=%d\n", r);
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    r = posix_spawnattr_setflags(&attr, POSIX_SPAWN_USEVFORK | POSIX_SPAWN_CLOEXEC_DEFAULT);
    printf("setflags=%d\n", r);
    char* args[] = {(char*)path, "--version", NULL};
    pid_t pid = 0;
    r = posix_spawn(&pid, path, &fa, &attr, args, NULL);
    printf("posix_spawn=%d pid=%d (%s)\n", r, (int)pid, strerror(r));
    if (pid > 0) {
        errno = 0;
        ssize_t w = write(p[1], "x", 1);
        printf("write=%zd errno=%d (%s)\n", w, errno, strerror(errno));
        int st = 0;
        waitpid(pid, &st, 0);
        printf("status=0x%x exited=%d code=%d signalled=%d sig=%d\n", st,
               WIFEXITED(st), WIFEXITED(st) ? WEXITSTATUS(st) : -1,
               WIFSIGNALED(st), WIFSIGNALED(st) ? WTERMSIG(st) : -1);
    }
    return 0;
}
