#include "JavaScript.h"
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <JavaScriptCore/JavaScriptCore.h>
#include <pthread/qos.h>

static char *copy_text(JSContextRef context, JSValueRef value) {
    JSStringRef string=JSValueToStringCopy(context,value,NULL);
    if(!string) return NULL;
    size_t size=JSStringGetMaximumUTF8CStringSize(string);
    char *text=malloc(size);
    if(text) JSStringGetUTF8CString(string,text,size);
    JSStringRelease(string);
    return text;
}

char *wrath_javascript(const char *source, char **error) {
    // Someone is waiting for this, whichever thread asked for it.
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0);
    *error=NULL;
    // A context of its own group has its own engine, so releasing it returns all of its memory.
    JSGlobalContextRef context=JSGlobalContextCreate(NULL);
    JSStringRef script=JSStringCreateWithUTF8CString(source);
    JSValueRef exception=NULL;
    JSValueRef value=JSEvaluateScript(context,script,NULL,NULL,1,&exception);
    char *result=NULL;
    if(value) result=copy_text(context,value);
    if(!result) *error=exception ? copy_text(context,exception) : NULL;
    if(!result && !*error) *error=strdup("The script returned no text.");
    JSStringRelease(script);
    JSGlobalContextRelease(context);
    return result;
}
#else
char *wrath_javascript(const char *source, char **error) {
    (void)source;
    *error=strdup("JavaScript is unavailable on this platform.");
    return NULL;
}
#endif
