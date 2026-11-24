/* pai-browser: start the agent's browser as the browser user (bead v3-0o5.4).
 *
 * Installed setuid root in the agent image, beside pai-sandbox. It becomes
 * uid/gid 1002 and nothing else, so the browser cannot read the agent's own
 * directory (keyring, secrets, ledger) and the shell (1001) cannot read the
 * browser's profile, whose cookies are a signed-in session. It runs only
 * Chromium, with arguments fixed here: no caller chooses the program, the
 * profile, or a debugging port. Control is --remote-debugging-pipe on fds 3
 * (commands in) and 4 (replies out), made here from the caller's stdin and
 * stdout, so the agent process that started it holds the only connection.
 *
 * The one thing passed through is the egress proxy, read from HTTPS_PROXY,
 * so the browser's traffic takes the same filtered way out as everything else.
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <signal.h>

#define BROWSER_ID 1002
#define CHROMIUM "/usr/lib/chromium/chromium"   /* the binary, not Debian's wrapper script, so our child is the browser */
#define PROFILE "/home/pai/browser"

/* End every process of the browser user: as 1002, which runs nothing else. */
static void stop_browser_user(void) {
    pid_t child = fork();
    if (child == 0) {
        if (setgroups(0, NULL) != 0 || setresgid(BROWSER_ID, BROWSER_ID, BROWSER_ID) != 0 ||
            setresuid(BROWSER_ID, BROWSER_ID, BROWSER_ID) != 0) _exit(1);
        kill(-1, SIGKILL);
        _exit(0);
    }
    if (child > 0) waitpid(child, NULL, 0);
}

/* pai-browser        start the browser (the pipe on stdin and stdout)
 * pai-browser stop   end it: the agent (uid 1000) may not signal uid 1002,
 *                    so a browser that will not close is stopped through here. */
int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "stop") == 0) { stop_browser_user(); return 0; }
    if (argc != 1) { fprintf(stderr, "usage: pai-browser [stop]\n"); return 2; }
    const char *proxy = getenv("HTTPS_PROXY");
    char proxy_arg[512] = "";
    if (proxy && *proxy) {
        if (strlen(proxy) > 400 || strpbrk(proxy, " \t\n")) {
            fprintf(stderr, "pai-browser: refusing an odd proxy value\n");
            return 2;
        }
        snprintf(proxy_arg, sizeof proxy_arg, "--proxy-server=%s", proxy);
    }
    /* The profile: made once, owned by the browser user, mode 700, and never
     * followed through a link someone else placed there. */
    struct stat st;
    if (lstat(PROFILE, &st) != 0) {
        if (mkdir(PROFILE, 0700) != 0 || chown(PROFILE, BROWSER_ID, BROWSER_ID) != 0) {
            perror("pai-browser: profile");
            return 126;
        }
    } else if (!S_ISDIR(st.st_mode) || st.st_uid != BROWSER_ID || (st.st_mode & 077)) {
        fprintf(stderr, "pai-browser: %s is not the browser's own directory (mode 700, uid %d)\n", PROFILE, BROWSER_ID);
        return 126;
    }
    /* A browser left by an agent process that restarted still holds the
     * profile (Alpha): the browser user runs nothing else in this container,
     * so every process of that user is ended, and the profile's singleton
     * files cleared, before a new browser starts. */
    {
        stop_browser_user();
        unlink(PROFILE "/SingletonLock");
        unlink(PROFILE "/SingletonSocket");
        unlink(PROFILE "/SingletonCookie");
    }
    if (setgroups(0, NULL) != 0 || setresgid(BROWSER_ID, BROWSER_ID, BROWSER_ID) != 0 ||
        setresuid(BROWSER_ID, BROWSER_ID, BROWSER_ID) != 0) {
        perror("pai-browser: could not become the browser user");
        return 126;
    }
    if (setuid(0) == 0 || geteuid() != BROWSER_ID || getegid() != BROWSER_ID) {
        fprintf(stderr, "pai-browser: privileges were not dropped\n");
        return 126;
    }
    umask(077);
    /* The pipe: the caller writes commands to our stdin and reads our stdout. */
    if (dup2(0, 3) != 3 || dup2(1, 4) != 4) { perror("pai-browser: pipe"); return 126; }
    int null = open("/dev/null", O_RDWR);
    if (null < 0 || dup2(null, 0) != 0 || dup2(null, 1) != 1) { perror("pai-browser: /dev/null"); return 126; }
    if (null > 4) close(null);
    char *env[] = { "HOME=" PROFILE, "LANG=C.UTF-8", NULL };
    char *chrome_argv[] = {
        CHROMIUM, "--headless=new", "--remote-debugging-pipe",
        "--user-data-dir=" PROFILE,
        /* Chromium's own sandbox needs privileges a container does not give;
         * the isolation here is the separate uid and the container. */
        "--no-sandbox",
        /* A container gives /dev/shm 64 MB, which a heavy page outgrows and
         * crashes on; /tmp is used instead. */
        "--disable-dev-shm-usage",
        "--no-first-run", "--no-default-browser-check", "--disable-sync",
        "--disable-background-networking", "--disable-component-update",
        "--disable-features=PasswordManagerOnboarding,AutofillServerCommunication",
        "--password-store=basic", "--use-mock-keychain",
        "--window-size=1280,800",
        proxy_arg[0] ? proxy_arg : NULL,
        NULL };
    execve(CHROMIUM, chrome_argv, env);
    perror("pai-browser: exec");
    return 127;
}
