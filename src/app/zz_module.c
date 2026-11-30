// 在 C 构造函数里注册 NAPI 模块，确保注册发生在库加载阶段，
// 不依赖 Go init 的执行时机。导出表由 Go 侧的 InitializeModule 填充。
#include <node_api.h>

extern napi_value InitializeModule(napi_env env, napi_value exports);

static napi_module ts_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = NULL,
    .nm_register_func = InitializeModule,
    .nm_modname = "tailscale",
    .nm_priv = NULL,
    .reserved = {0},
};

__attribute__((constructor)) static void register_ts_module(void) {
  napi_module_register(&ts_module);
}
