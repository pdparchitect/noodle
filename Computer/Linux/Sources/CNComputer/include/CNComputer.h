#ifndef CNCOMPUTER_H
#define CNCOMPUTER_H

/// Adds `capability`, which the process holds already, to its ambient set, so programs it starts hold it too.
/// Returns 0, or -1 with errno set.
int ncomputer_raise_ambient(int capability);

#endif
