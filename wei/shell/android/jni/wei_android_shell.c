#include <android/log.h>
#include <jni.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define LOG_TAG "WeiCore"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

typedef uint16_t *moonbit_string_t;

void moonbit_init(void);
moonbit_string_t moonbit_make_string_raw(int32_t size);
void moonbit_decref(void *obj);
int32_t wei_run(void);
const uint16_t *deng_ops(void);
int32_t deng_dirty(void);
void deng_draw_ack(int64_t frame_seq);
void deng_ui_event(int32_t handler_id, const uint16_t *payload);
void deng_key(const uint16_t *name);
void deng_input_focused(void);
void deng_platform_info(const uint16_t *json);

static JavaVM *g_vm;
static jobject g_host;
static jmethodID m_poll_event;
static jmethodID m_on_ops;
static jmethodID m_wakeup;
static jmethodID m_on_core_exit;
static jmethodID m_int_value;
static jmethodID m_long_value;
static pthread_t g_core_thread;
static int g_started = 0;
static int32_t moonbit_string_len(const uint16_t *s) {
  return (int32_t)((const uint32_t *)s)[-1];
}

static JNIEnv *attach_env(int *did_attach) {
  *did_attach = 0;
  if (!g_vm) return NULL;
  JNIEnv *env = NULL;
  jint status = (*g_vm)->GetEnv(g_vm, (void **)&env, JNI_VERSION_1_6);
  if (status == JNI_OK) return env;
  status = (*g_vm)->AttachCurrentThread(g_vm, &env, NULL);
  if (status != JNI_OK) return NULL;
  *did_attach = 1;
  return env;
}

static void detach_if_needed(int did_attach) {
  if (did_attach && g_vm) (*g_vm)->DetachCurrentThread(g_vm);
}

static moonbit_string_t copy_jstring(JNIEnv *env, jstring value) {
  if (!value) value = (*env)->NewStringUTF(env, "");
  jsize len = (*env)->GetStringLength(env, value);
  const jchar *chars = (*env)->GetStringChars(env, value, NULL);
  moonbit_string_t copy = moonbit_make_string_raw(len);
  if (copy && chars) memcpy(copy, chars, (size_t)len * sizeof(uint16_t));
  if (chars) (*env)->ReleaseStringChars(env, value, chars);
  return copy;
}

static void delete_local(JNIEnv *env, jobject obj) {
  if (obj) (*env)->DeleteLocalRef(env, obj);
}

static jint boxed_int(JNIEnv *env, jobject obj) {
  jint value = (*env)->CallIntMethod(env, obj, m_int_value);
  delete_local(env, obj);
  return value;
}

static jlong boxed_long(JNIEnv *env, jobject obj) {
  jlong value = (*env)->CallLongMethod(env, obj, m_long_value);
  delete_local(env, obj);
  return value;
}

static void dispatch_event_array(JNIEnv *env, jobjectArray arr) {
  if (!arr) return;
  jobject type_obj = (*env)->GetObjectArrayElement(env, arr, 0);
  jobject handler_obj = (*env)->GetObjectArrayElement(env, arr, 1);
  jstring payload = (jstring)(*env)->GetObjectArrayElement(env, arr, 2);
  jobject seq_obj = (*env)->GetObjectArrayElement(env, arr, 3);
  jint type = boxed_int(env, type_obj);
  jint handler = boxed_int(env, handler_obj);
  jlong seq = boxed_long(env, seq_obj);

  if (type == 0) {
    moonbit_string_t text = copy_jstring(env, payload);
    deng_ui_event(handler, text);
    moonbit_decref(text);
  } else if (type == 1) {
    moonbit_string_t name = copy_jstring(env, payload);
    deng_key(name);
    moonbit_decref(name);
  } else if (type == 2) {
    deng_input_focused();
  } else if (type == 3) {
    deng_draw_ack((int64_t)seq);
  } else if (type == 5) {
    moonbit_string_t json = copy_jstring(env, payload);
    deng_platform_info(json);
    moonbit_decref(json);
  }
  delete_local(env, (jobject)payload);
  delete_local(env, (jobject)arr);
}

static void pull_ops(JNIEnv *env) {
  if (!g_host || !m_on_ops || deng_dirty() == 0) return;
  const uint16_t *json = deng_ops();
  if (!json) return;
  int32_t len = moonbit_string_len(json);
  jstring copy = (*env)->NewString(env, (const jchar *)json, len);
  moonbit_decref((void *)json);
  if (copy) {
    (*env)->CallVoidMethod(env, g_host, m_on_ops, copy);
    delete_local(env, (jobject)copy);
  }
}

int32_t wei_shell_init(void) {
  LOGI("android semantic shell init");
  return 0;
}

int32_t wei_shell_poll(int32_t timeout_ms) {
  int attached = 0;
  JNIEnv *env = attach_env(&attached);
  if (!env || !g_host) {
    usleep(20 * 1000);
    detach_if_needed(attached);
    return 0;
  }

  jlong wait = timeout_ms < 0 ? -1 : (jlong)timeout_ms;
  for (int round = 0; round < 24; round++) {
    jobjectArray arr = (jobjectArray)(*env)->CallObjectMethod(
        env, g_host, m_poll_event, round == 0 ? wait : (jlong)0);
    if ((*env)->ExceptionCheck(env)) {
      (*env)->ExceptionDescribe(env);
      (*env)->ExceptionClear(env);
      break;
    }
    if (!arr) break;
    dispatch_event_array(env, arr);
  }
  pull_ops(env);
  detach_if_needed(attached);
  return 0;
}

void wei_shell_wakeup(void) {
  int attached = 0;
  JNIEnv *env = attach_env(&attached);
  if (!env || !g_host || !m_wakeup) {
    detach_if_needed(attached);
    return;
  }
  (*env)->CallVoidMethod(env, g_host, m_wakeup);
  if ((*env)->ExceptionCheck(env)) {
    (*env)->ExceptionDescribe(env);
    (*env)->ExceptionClear(env);
  }
  detach_if_needed(attached);
}

void wei_shell_terminate(void) {
  LOGI("android semantic shell terminate");
}

static void *core_main(void *unused) {
  (void)unused;
  int attached = 0;
  JNIEnv *env = attach_env(&attached);
  (void)env;
  moonbit_init();
  int32_t rc = wei_run();
  LOGI("wei_run exited: %d", rc);
  if (env && g_host && m_on_core_exit) {
    (*env)->CallVoidMethod(env, g_host, m_on_core_exit, (jint)rc);
  }
  detach_if_needed(attached);
  return NULL;
}

JNIEXPORT void JNICALL Java_dev_wei_android_WeiCore_nativeStart(
    JNIEnv *env, jobject thiz, jstring home_dir, jint debug_port) {
  if (g_started) {
    jobject replacement = (*env)->NewGlobalRef(env, thiz);
    if (replacement) {
      if (g_host) (*env)->DeleteGlobalRef(env, g_host);
      g_host = replacement;
    }
    return;
  }
  const char *home = (*env)->GetStringUTFChars(env, home_dir, NULL);
  if (home) {
    setenv("WEI_HOME", home, 1);
    setenv("HOME", home, 1);
    (*env)->ReleaseStringUTFChars(env, home_dir, home);
  }
  if (debug_port >= 0) {
    char port_text[16];
    snprintf(port_text, sizeof(port_text), "%d", (int)debug_port);
    setenv("WEI_DEBUG_PORT", port_text, 1);
  }

  jclass cls = (*env)->GetObjectClass(env, thiz);
  m_poll_event = (*env)->GetMethodID(env, cls, "pollEvent", "(J)[Ljava/lang/Object;");
  m_on_ops = (*env)->GetMethodID(env, cls, "onOps", "(Ljava/lang/String;)V");
  m_wakeup = (*env)->GetMethodID(env, cls, "wakeup", "()V");
  m_on_core_exit = (*env)->GetMethodID(env, cls, "onCoreExit", "(I)V");
  jclass integer_cls = (*env)->FindClass(env, "java/lang/Integer");
  jclass long_cls = (*env)->FindClass(env, "java/lang/Long");
  m_int_value = (*env)->GetMethodID(env, integer_cls, "intValue", "()I");
  m_long_value = (*env)->GetMethodID(env, long_cls, "longValue", "()J");
  delete_local(env, (jobject)integer_cls);
  delete_local(env, (jobject)long_cls);
  delete_local(env, (jobject)cls);

  if (!m_poll_event || !m_on_ops || !m_wakeup || !m_int_value || !m_long_value) {
    LOGE("missing WeiCore bridge methods");
    return;
  }
  g_host = (*env)->NewGlobalRef(env, thiz);
  if (!g_host) {
    LOGE("failed to retain WeiCore bridge");
    return;
  }
  g_started = 1;
  int rc = pthread_create(&g_core_thread, NULL, core_main, NULL);
  if (rc != 0) {
    LOGE("pthread_create failed: %d", rc);
    (*env)->DeleteGlobalRef(env, g_host);
    g_host = NULL;
    g_started = 0;
  }
}

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {
  (void)reserved;
  g_vm = vm;
  return JNI_VERSION_1_6;
}
