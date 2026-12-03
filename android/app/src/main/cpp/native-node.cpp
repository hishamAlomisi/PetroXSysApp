#include <jni.h>
#include <node.h>
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <unistd.h>

namespace {
std::atomic<bool> started{false};

std::string getString(JNIEnv* env, jstring value) {
    const char* bytes = env->GetStringUTFChars(value, nullptr);
    if (bytes == nullptr) return {};
    std::string result(bytes);
    env->ReleaseStringUTFChars(value, bytes);
    return result;
}
}

extern "C" JNIEXPORT jint JNICALL
Java_com_petrox_petrox_1app_NativeNode_start(
    JNIEnv* env, jobject, jobjectArray arguments, jobjectArray environment) {
    if (started.exchange(true)) return -2;
    const auto envCount = env->GetArrayLength(environment);
    if (envCount % 2 != 0) return -3;
    for (jsize i = 0; i < envCount; i += 2) {
        auto nameValue = static_cast<jstring>(env->GetObjectArrayElement(environment, i));
        auto dataValue = static_cast<jstring>(env->GetObjectArrayElement(environment, i + 1));
        const auto name = getString(env, nameValue);
        const auto data = getString(env, dataValue);
        env->DeleteLocalRef(nameValue);
        env->DeleteLocalRef(dataValue);
        if (name.empty() || setenv(name.c_str(), data.c_str(), 1) != 0) return -4;
    }
    const auto count = env->GetArrayLength(arguments);
    if (count < 2) return -5;
    std::vector<std::string> values;
    size_t bytes = 0;
    for (jsize i = 0; i < count; ++i) {
        auto value = static_cast<jstring>(env->GetObjectArrayElement(arguments, i));
        values.push_back(getString(env, value));
        env->DeleteLocalRef(value);
        bytes += values.back().size() + 1;
    }
    // libuv expects argv strings on contiguous memory, including a null
    // sentinel. Node may mutate this memory when setting process.title.
    std::vector<char> buffer(bytes);
    std::vector<char*> argv(count + 1, nullptr);
    auto cursor = buffer.data();
    for (jsize i = 0; i < count; ++i) {
        argv[i] = cursor;
        std::memcpy(cursor, values[i].c_str(), values[i].size() + 1);
        cursor += values[i].size() + 1;
    }
    const auto path = values.back();
    const auto separator = path.find_last_of('/');
    if (separator != std::string::npos && chdir(path.substr(0, separator).c_str()) != 0) return -6;
    return node::Start(count, argv.data());
}

