#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

static int log_fd = -1;

static long now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long)ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

static void log_line(const char *fmt, ...) {
  if (log_fd < 0) return;
  char buf[1024];
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  if (n > 0) {
    if (n > (int)sizeof(buf)) n = (int)sizeof(buf);
    write(log_fd, buf, (size_t)n);
  }
}

static void die(const char *msg) {
  log_line("[driver] fatal: %s errno=%d (%s)\n", msg, errno, strerror(errno));
  fprintf(stderr, "%s: %s\n", msg, strerror(errno));
  exit(1);
}

static int write_all(int fd, const char *s) {
  size_t left = strlen(s);
  const char *p = s;
  while (left > 0) {
    ssize_t n = write(fd, p, left);
    if (n < 0) {
      if (errno == EINTR) continue;
      return -1;
    }
    p += n;
    left -= (size_t)n;
  }
  if (log_fd >= 0) log_line("\n[driver] send: %s", s);
  return 0;
}

static int wait_for_text(int fd, const char *needle, int timeout_ms) {
  const long deadline = now_ms() + timeout_ms;
  char window[4096];
  size_t used = 0;
  memset(window, 0, sizeof(window));

  while (now_ms() < deadline) {
    long remain = deadline - now_ms();
    struct timeval tv;
    tv.tv_sec = remain / 1000;
    tv.tv_usec = (remain % 1000) * 1000;
    fd_set rfds;
    FD_ZERO(&rfds);
    FD_SET(fd, &rfds);
    int rv = select(fd + 1, &rfds, NULL, NULL, &tv);
    if (rv < 0) {
      if (errno == EINTR) continue;
      return -1;
    }
    if (rv == 0) break;

    char buf[1024];
    ssize_t n = read(fd, buf, sizeof(buf));
    if (n <= 0) return -1;
    if (log_fd >= 0) write(log_fd, buf, (size_t)n);

    if ((size_t)n >= sizeof(window) - 1) {
      memcpy(window, buf + n - (sizeof(window) - 1), sizeof(window) - 1);
      used = sizeof(window) - 1;
    } else {
      if (used + (size_t)n >= sizeof(window)) {
        size_t keep = sizeof(window) / 2;
        memmove(window, window + used - keep, keep);
        used = keep;
      }
      memcpy(window + used, buf, (size_t)n);
      used += (size_t)n;
    }
    window[used] = '\0';
    if (strstr(window, needle)) return 0;
  }
  log_line("\n[driver] timeout waiting for: %s\n", needle);
  return 1;
}

static pid_t spawn_clienttest(int *master_out) {
  int master = posix_openpt(O_RDWR | O_NOCTTY);
  if (master < 0) die("posix_openpt");
  if (grantpt(master) != 0) die("grantpt");
  if (unlockpt(master) != 0) die("unlockpt");
  char *slave_name = ptsname(master);
  if (!slave_name) die("ptsname");

  pid_t pid = fork();
  if (pid < 0) die("fork");
  if (pid == 0) {
    setsid();
    int slave = open(slave_name, O_RDWR);
    if (slave < 0) _exit(127);
    ioctl(slave, TIOCSCTTY, 0);
    dup2(slave, STDIN_FILENO);
    dup2(slave, STDOUT_FILENO);
    dup2(slave, STDERR_FILENO);
    if (slave > STDERR_FILENO) close(slave);
    execl("/vendor/bin/clienttest", "clienttest", (char *)NULL);
    _exit(127);
  }

  *master_out = master;
  return pid;
}

static int run_set_cycle(const char *setter_code, const char *getter_code,
                         const char *prompt, const char *set_done,
                         const char *set_value, const char *rollback_value,
                         int hold_ms) {
  int fd = -1;
  pid_t pid = spawn_clienttest(&fd);
  int rc = 0;

  if (wait_for_text(fd, "Please enter your choice:", 12000) != 0) rc = 2;
  if (!rc && write_all(fd, "000\r") != 0) rc = 2;
  if (!rc && wait_for_text(fd, "Please enter your choice:", 12000) != 0) rc = 2;
  if (!rc && write_all(fd, setter_code) != 0) rc = 2;
  if (!rc && wait_for_text(fd, prompt, 8000) != 0) rc = 2;
  if (!rc && write_all(fd, set_value) != 0) rc = 2;
  if (!rc && wait_for_text(fd, set_done, 10000) != 0) rc = 2;

  log_line("\n[driver] hold_ms=%d before rollback\n", hold_ms);
  usleep((useconds_t)hold_ms * 1000);

  // 回滚优先级最高：即使前面的等待超时，也尽量把 vendor 状态切回原值。
  wait_for_text(fd, "Please enter your choice:", 4000);
  write_all(fd, setter_code);
  wait_for_text(fd, prompt, 4000);
  write_all(fd, rollback_value);
  wait_for_text(fd, set_done, 10000);

  wait_for_text(fd, "Please enter your choice:", 4000);
  write_all(fd, getter_code);
  wait_for_text(fd, "has been executed", 10000);
  write_all(fd, "\003");

  kill(pid, SIGINT);
  int status = 0;
  waitpid(pid, &status, 0);
  close(fd);
  log_line("\n[driver] child_status=%d rc=%d\n", status, rc);
  return rc;
}

static int run_set_only_cycle(const char *setter_code, const char *prompt,
                              const char *set_done, const char *set_value,
                              const char *rollback_value, int hold_ms) {
  int fd = -1;
  pid_t pid = spawn_clienttest(&fd);
  int rc = 0;

  if (wait_for_text(fd, "Please enter your choice:", 12000) != 0) rc = 2;
  if (!rc && write_all(fd, "000\r") != 0) rc = 2;
  if (!rc && wait_for_text(fd, "Please enter your choice:", 12000) != 0) rc = 2;
  if (!rc && write_all(fd, setter_code) != 0) rc = 2;
  if (!rc && wait_for_text(fd, prompt, 8000) != 0) rc = 2;
  if (!rc && write_all(fd, set_value) != 0) rc = 2;
  if (!rc && wait_for_text(fd, set_done, 10000) != 0) rc = 2;

  log_line("\n[driver] hold_ms=%d before rollback\n", hold_ms);
  usleep((useconds_t)hold_ms * 1000);

  // 这个入口没有 get 方法，结束前只能用同一个 setter 回滚。
  wait_for_text(fd, "Please enter your choice:", 4000);
  write_all(fd, setter_code);
  wait_for_text(fd, prompt, 4000);
  write_all(fd, rollback_value);
  wait_for_text(fd, set_done, 10000);
  write_all(fd, "\003");

  kill(pid, SIGINT);
  int status = 0;
  waitpid(pid, &status, 0);
  close(fd);
  log_line("\n[driver] child_status=%d rc=%d\n", status, rc);
  return rc;
}

static void usage(const char *argv0) {
  fprintf(stderr,
          "usage:\n"
          "  %s setalt-cycle <set_mode> <rollback_mode> <hold_ms> <log_path>\n"
          "  %s sethub-cycle <set_mode> <rollback_mode> <hold_ms> <log_path>\n"
          "  %s switchport-cycle <set_port> <rollback_port> <hold_ms> <log_path>\n",
          argv0, argv0, argv0);
}

int main(int argc, char **argv) {
  if (argc != 6) {
    usage(argv[0]);
    return 2;
  }

  const char *cmd = argv[1];
  const char *set_mode = argv[2];
  const char *rollback_mode = argv[3];
  int hold_ms = atoi(argv[4]);
  const char *log_path = argv[5];
  if (hold_ms < 0 || hold_ms > 60000) {
    fprintf(stderr, "invalid hold_ms\n");
    return 2;
  }

  log_fd = open(log_path, O_CREAT | O_TRUNC | O_WRONLY, 0644);
  if (log_fd < 0) die("open log");

  char set_value[64];
  char rollback_value[64];
  snprintf(set_value, sizeof(set_value), "%s\r", set_mode);
  snprintf(rollback_value, sizeof(rollback_value), "%s\r", rollback_mode);
  log_line("[driver] cmd=%s set=%s rollback=%s hold_ms=%d\n", cmd, set_mode,
           rollback_mode, hold_ms);

  int rc;
  if (!strcmp(cmd, "setalt-cycle")) {
    rc = run_set_cycle("093\r", "094\r", "usbCAltMode =",
                       "SetUsbCAltMode has been executed", set_value,
                       rollback_value, hold_ms);
  } else if (!strcmp(cmd, "sethub-cycle")) {
    rc = run_set_cycle("095\r", "096\r", "usbHubMode =",
                       "SetUsbHubMode has been executed", set_value,
                       rollback_value, hold_ms);
  } else if (!strcmp(cmd, "switchport-cycle")) {
    rc = run_set_only_cycle("088\r", "[port]:",
                            "SetUSB_SwitchPort has been executed", set_value,
                            rollback_value, hold_ms);
  } else {
    usage(argv[0]);
    rc = 2;
  }

  close(log_fd);
  return rc;
}
