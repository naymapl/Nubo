#include "ccurl.h"

void kc_global_init(void) { curl_global_init(CURL_GLOBAL_DEFAULT); }
CURLcode kc_setopt_long(CURL *h, CURLoption opt, long v) { return curl_easy_setopt(h, opt, v); }
CURLcode kc_setopt_off(CURL *h, CURLoption opt, curl_off_t v) { return curl_easy_setopt(h, opt, v); }
CURLcode kc_setopt_str(CURL *h, CURLoption opt, const char *v) { return curl_easy_setopt(h, opt, v); }
CURLcode kc_setopt_ptr(CURL *h, CURLoption opt, void *v) { return curl_easy_setopt(h, opt, v); }
CURLcode kc_setopt_write(CURL *h, kc_data_cb cb, void *ud) {
    curl_easy_setopt(h, CURLOPT_WRITEFUNCTION, cb);
    return curl_easy_setopt(h, CURLOPT_WRITEDATA, ud);
}
CURLcode kc_setopt_read(CURL *h, kc_data_cb cb, void *ud) {
    curl_easy_setopt(h, CURLOPT_READFUNCTION, cb);
    return curl_easy_setopt(h, CURLOPT_READDATA, ud);
}
CURLcode kc_setopt_xfer(CURL *h, kc_xfer_cb cb, void *ud) {
    curl_easy_setopt(h, CURLOPT_XFERINFOFUNCTION, cb);
    curl_easy_setopt(h, CURLOPT_XFERINFODATA, ud);
    return curl_easy_setopt(h, CURLOPT_NOPROGRESS, 0L);
}
CURLcode kc_setopt_debug(CURL *h, kc_debug_cb cb, void *ud) {
    curl_easy_setopt(h, CURLOPT_DEBUGFUNCTION, cb);
    curl_easy_setopt(h, CURLOPT_DEBUGDATA, ud);
    return curl_easy_setopt(h, CURLOPT_VERBOSE, 1L);
}
CURLcode kc_getinfo_long(CURL *h, CURLINFO info, long *out) { return curl_easy_getinfo(h, info, out); }
CURLcode kc_getinfo_str(CURL *h, CURLINFO info, char **out) { return curl_easy_getinfo(h, info, out); }
long kc_readfunc_abort(void) { return CURL_READFUNC_ABORT; }
