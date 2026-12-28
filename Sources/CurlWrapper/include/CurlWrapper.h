#ifndef CURL_WRAPPER_H
#define CURL_WRAPPER_H
// curl_cffi's native half, which iOS has no package for. Register it as the built-in module "curl_cffi._wrapper".
struct _object *PyInit__wrapper(void);
#endif
