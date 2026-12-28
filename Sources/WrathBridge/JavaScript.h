#ifndef WRATH_JAVASCRIPT_H
#define WRATH_JAVASCRIPT_H
// Runs `source` in a new, empty JavaScript context and returns the text of its last statement, or NULL with
// `*error` set. The context has no access to files, the network or the app. Release either string with free.
char *wrath_javascript(const char *source, char **error);
#endif
