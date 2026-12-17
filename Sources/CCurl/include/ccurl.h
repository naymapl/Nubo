#ifndef CCURL_H
#define CCURL_H
#include <curl/curl.h>

typedef size_t (*kc_data_cb)(char *ptr, size_t size, size_t nmemb, void *userdata);
typedef int (*kc_xfer_cb)(void *clientp, curl_off_t dltotal, curl_off_t dlnow, curl_off_t ultotal, curl_off_t ulnow);
typedef int (*kc_debug_cb)(CURL *h, curl_infotype type, char *data, size_t size, void *userdata);

void kc_global_init(void);
CURLcode kc_setopt_long(CURL *h, CURLoption opt, long v);
CURLcode kc_setopt_off(CURL *h, CURLoption opt, curl_off_t v);
CURLcode kc_setopt_str(CURL *h, CURLoption opt, const char *v);
CURLcode kc_setopt_ptr(CURL *h, CURLoption opt, void *v);
CURLcode kc_setopt_write(CURL *h, kc_data_cb cb, void *ud);
CURLcode kc_setopt_read(CURL *h, kc_data_cb cb, void *ud);
CURLcode kc_setopt_xfer(CURL *h, kc_xfer_cb cb, void *ud);
CURLcode kc_setopt_debug(CURL *h, kc_debug_cb cb, void *ud);
CURLcode kc_getinfo_long(CURL *h, CURLINFO info, long *out);
CURLcode kc_getinfo_str(CURL *h, CURLINFO info, char **out);
long kc_readfunc_abort(void);
#endif
