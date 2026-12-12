// Put into the engine's browser process by the stub. Links nothing but the C library, because the engine
// sets up its memory allocator before any other library may load. Once the engine's own framework is in
// memory, this opens the Cove shell from the main queue, before the first window is drawn.
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdlib.h>
#include <string.h>
#include <syslog.h>

static char *shell;

static void added(const struct mach_header *mh, intptr_t slide) {
  Dl_info i;
  if (!shell || !dladdr(mh, &i) || !i.dli_fname) return;
  const char *name = strrchr(i.dli_fname, '/');
  if (!name || !strstr(name, " Framework")) return;
  char *path = shell;
  shell = NULL;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!dlopen(path, RTLD_NOW)) syslog(LOG_ERR, "Cove shell did not load: %s", dlerror());
  });
}

__attribute__((constructor)) static void start(void) {
  // Helper processes must not inherit either.
  unsetenv("DYLD_INSERT_LIBRARIES");
  const char *s = getenv("COVE_SHELL");
  if (s) shell = strdup(s);
  unsetenv("COVE_SHELL");
  if (shell) _dyld_register_func_for_add_image(added);
}
