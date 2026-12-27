/// Keeps the tests away from real files and servers. See TestGuard.c.
///
/// True when the guard is on. It turns itself on as soon as the test bundle loads.
int test_guard_is_on(void);
