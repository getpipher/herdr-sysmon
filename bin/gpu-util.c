/*
 * gpu-util — rootless GPU utilization for Apple Silicon.
 *
 * Reads the GPU's "Device Utilization %" out of the IORegistry
 * (PerformanceStatistics on the AGX accelerator service). Pure user-space
 * IOKit access — no sudo, no powermetrics, no private framework linkage
 * (the symbols used are all public IOKit/CoreFoundation APIs).
 *
 * Usage:   gpu-util            prints an integer percent (e.g. "3")
 *                              prints "--" when no GPU/stat is found.
 *          gpu-util --raw      same, but exits 1 when unavailable
 *
 * The chip-generation-specific class name (AGXAcceleratorG14X, G13, …)
 * is deliberately NOT matched by name; the recursive property search finds
 * whatever accelerator the current SoC exposes, so the helper survives
 * future GPU generations without changes.
 *
 * Build (macOS, Xcode CLT):
 *   clang -O2 -framework IOKit -framework CoreFoundation \
 *         -o gpu-util gpu-util.c
 */

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdio.h>
#include <stdlib.h>

/* The utilization value lives NESTED inside the accelerator's
 * "PerformanceStatistics" dictionary, so the search must first locate
 * that top-level property, then read the sub-key from the dict. */
#define STATS_KEY CFSTR("PerformanceStatistics")
#define UTIL_KEY CFSTR("Device Utilization %")

int main(int argc, char *argv[]) {
  int raw = (argc > 1 && strcmp(argv[1], "--raw") == 0);

  io_registry_entry_t root = MACH_PORT_NULL;
  root = IORegistryGetRootEntry(kIOMainPortDefault);
  if (root == MACH_PORT_NULL) {
    raw ? exit(1) : puts("--");
    return 0;
  }

  /* Recursive search over the IOService plane; matching=NULL → any entry.
   * Returns a retained CFNumber when found. */
  CFTypeRef stats = IORegistryEntrySearchCFProperty(
      root, kIOServicePlane, STATS_KEY, NULL, kIORegistryIterateRecursively);
  CFTypeRef value = NULL;
  if (stats != NULL) {
    if (CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
      value = CFDictionaryGetValue(stats, UTIL_KEY);
      if (value != NULL) CFRetain(value);
    }
    CFRelease(stats);
  }

  if (value == NULL) {
    /* No discrete/integrated GPU stats exposed (e.g. headless VM) */
    raw ? exit(1) : puts("--");
    return 0;
  }

  if (CFGetTypeID(value) == CFNumberGetTypeID()) {
    int pct = -1;
    if (CFNumberGetValue(value, kCFNumberIntType, &pct) && pct >= 0) {
      printf("%d\n", pct);
      CFRelease(value);
      return 0;
    }
  }
  CFRelease(value);
  raw ? exit(1) : puts("--");
  return 0;
}
