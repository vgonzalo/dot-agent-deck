// SO_PEERPIDFD for kernels older than 6.5, in Pipemesh's CI only
// (scripts/pipemesh-peerpidfd.sh installs it there).
//
// The composer probe names a connecting helper by the socket's
// SO_PEERPIDFD (src/composer_probe/attest.rs), which Linux added in 6.5.
// Lambda's MicroVM runners run kernel 6.1, where the option fails with
// ENOPROTOOPT, the daemon refuses the helper, and the tests that need its
// reading fail. This wraps glibc's getsockopt: when the kernel refuses
// SOL_SOCKET/SO_PEERPIDFD with ENOPROTOOPT, it answers with
// pidfd_open(SO_PEERCRED's pid) instead, as the kernel would have. Every
// other call, and every call on a kernel that has the option, goes
// straight through.
//
// The emulation is weaker than the real option: SO_PEERCRED's pid was
// recorded at connect(), and a pid can be reused before pidfd_open, which
// is exactly why the deck has no such fallback of its own. In a CI job,
// where nothing races to reuse a helper's pid, the difference never shows;
// a kernel with SO_PEERPIDFD (the k8s runners, developers' machines) never
// loads this.

#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

#ifndef SO_PEERPIDFD
#define SO_PEERPIDFD 77
#endif

typedef int (*getsockopt_fn)(int, int, int, void *, socklen_t *);

int getsockopt(int fd, int level, int name, void *value, socklen_t *len) {
  static getsockopt_fn real;
  if (!real) {
    real = (getsockopt_fn)dlsym(RTLD_NEXT, "getsockopt");
    if (!real) {
      errno = ENOSYS;
      return -1;
    }
  }
  int rc = real(fd, level, name, value, len);
  if (rc == 0 || level != SOL_SOCKET || name != SO_PEERPIDFD || errno != ENOPROTOOPT)
    return rc;
  if (!value || !len || *len < (socklen_t)sizeof(int)) {
    errno = EINVAL;
    return -1;
  }
  struct ucred cred;
  socklen_t cred_len = sizeof cred;
  if (real(fd, SOL_SOCKET, SO_PEERCRED, &cred, &cred_len) != 0)
    return -1;
  if (cred.pid <= 0) {
    // No peer process (an unconnected socket, or one from another pid
    // namespace): what the kernel answers there too.
    errno = ENODATA;
    return -1;
  }
  // pidfd_open's descriptor is close-on-exec, as SO_PEERPIDFD's is.
  long pidfd = syscall(SYS_pidfd_open, cred.pid, 0);
  if (pidfd < 0)
    return -1;
  *(int *)value = (int)pidfd;
  *len = sizeof(int);
  return 0;
}
