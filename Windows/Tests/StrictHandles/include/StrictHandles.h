#ifndef NOODLE_STRICT_HANDLES_H
#define NOODLE_STRICT_HANDLES_H

/// 1 when Windows raises an exception on every use or close of a handle that is not open in the test process; 0 when
/// switched off with NOODLE_STRICT_HANDLES=0; below 0 when Windows refused.
int noodle_strict_handles_state(void);

#endif
