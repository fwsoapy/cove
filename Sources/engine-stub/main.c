// The engine app's main executable. Starts the real engine only when the Cove launcher asked for it;
// otherwise (for example a click on a pinned Dock icon) it opens the launcher and its lock screen.
#include <libgen.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/param.h>
#include <unistd.h>

int main(int argc, char **argv) {
  char path[MAXPATHLEN], target[MAXPATHLEN + 64];
  uint32_t size = sizeof path;
  if (!getenv("COVE_LAUNCH") || _NSGetExecutablePath(path, &size) != 0) {
    execl("/usr/bin/open", "open", "-b", "app.cove.launcher", (char *)NULL);
    return 1;
  }
  unsetenv("COVE_LAUNCH");
  // Cove's interface is loaded into the engine. The loader removes this variable again, so the engine's
  // helper processes start without it.
  const char *loader = getenv("COVE_LOADER");
  if (loader && getenv("COVE_SHELL")) setenv("DYLD_INSERT_LIBRARIES", loader, 1);
  unsetenv("COVE_LOADER");
  snprintf(target, sizeof target, "%s/Google Chrome for Testing", dirname(path));
  argv[0] = target;
  execv(target, argv);
  return 1;
}
