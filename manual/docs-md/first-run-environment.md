# 首跑环境：把 `hello` 真正跑起来

这份文档只回答一个问题：**在一台干净的机器上，为什么 `./manual/samples/hello/run.sh` 会失败，以及每一类失败怎么处置。**

它不是安装指南，也不承诺平台矩阵；平台口径见根 README 的《支持平台》。这里的每条结论都在下列实测环境里跑过：

| 项 | 实测值 |
|---|---|
| 系统 | macOS 15.7.3 (24G419), arm64 |
| `cjc` / `cjpm` | `Cangjie Compiler: 1.2.0 (cjnative)` / `Cangjie Project Manager: 1.2.0` |
| `stdx` | `1.2.0.1`，平台目录名 `darwin_aarch64_cjnative` |
| 验证手段 | `./manual/samples/hello/run.sh`、`scripts/ci/run-tiered-tests.sh --tier 4` |

Linux / Windows 未在本轮实测，请勿把本文的路径细节直接套用。

## 1. 最小前置

1. `cjc` 与 `cjpm` 在 `PATH` 上，或者先 `source "$CANGJIE_HOME/envsetup.sh"`。
2. `CANGJIE_HOME` **必须显式可见**——样例 runner 靠它定位仓颉运行时库目录。仅把 `cjpm` 放上 `PATH` 不够。
3. `CANGJIE_STDX_PATH` 下应是 stdx 1.2.x 的 `*_cjnative` 目录布局（见下一节）。

第 3 条是当前最容易被卡住的地方，见下一节。

## 2. stdx 目录名：`*_cjnative`

`cjpm.toml` 与固定的 `lisi` 都把 Linux / macOS 的 stdx 目录声明为 stdx 1.2.x 的 `*_cjnative` 命名：

```
${CANGJIE_STDX_PATH}/darwin_aarch64_cjnative/static/stdx
```

目录对不上时，`cjpm build` 会在依赖解析阶段就失败，报：

```
Error: can not find path '<...>/darwin_aarch64_cjnative/static/stdx' which is listed in
       'target.aarch64-apple-darwin.bin-dependencies' field at
       ~/.cjpm/git/lisi/<sha>/cjpm.toml
Error: cjpm build failed
```

如果 `CANGJIE_STDX_PATH` 根本没设，路径会插值成空串，报错变成 `can not find path '/darwin_...'`——这是同一个问题的两种表现。

处置：确认 `CANGJIE_STDX_PATH` 指向 stdx 1.2.x 解压后的平台目录，其下应包含 `<platform>_<arch>_cjnative/static/stdx`（macOS arm64 为 `darwin_aarch64_cjnative/static/stdx`，Linux x86_64 为 `linux_x86_64_cjnative/static/stdx`）。

> 历史说明：早期 `cjpm.toml` 与 lisi 曾引用旧名 `cj_stdx_darwin_aarch64_llvm` 等 `*_llvm` 目录，需要在仓库外建目录别名绕过；该配置已在 2026-12-16 对齐为 `*_cjnative`，不再需要别名。

## 3. macOS 上的 `SDKROOT`

`cjc` 1.2.0 生成的链接命令带 `-syslibroot /`，而 macOS 15 起 `/usr/lib` 下已经没有 `libSystem.tbd`（它只存在于 Xcode SDK 里）。症状是链接期一大批 libSystem 符号解析不到：

```
ld64.lld: error: library not found for -lSystem
ld64.lld: error: undefined symbol: __dyld_image_count
ld64.lld: error: undefined symbol: _dladdr
```

直接跑 `cjpm build` 时需要自己给：

```sh
export SDKROOT=$(xcrun --show-sdk-path)
```

样例 runner（`manual/samples/_shared/run_server_sample.sh` 与 `client/run_demo.sh`）会自己用 `xcrun` 补 `SDKROOT`，跑样例不需要手工设。

## 4. 样例链接期缺 stdx 静态库

如果 `cjpm build` 过去了，但样例在链接时报下面这类符号缺失，说明**样例那一跳**没拿到 stdx 静态库：

```
ld64.lld: error: undefined symbol: _stdx.net.tls:TlsServerConfig.ti
ld64.lld: error: undefined symbol: __CN13stdx.net.http13ServerBuilder18maxRequestBodySizeHl
```

样例 runner 的探测顺序是：`IGNITE_STDX_STATIC` → `CANGJIE_STDX_PATH`。当 `CANGJIE_STDX_PATH` 指向别名或符号链接目录时，探测可能命中链接名却收集不到静态库。此时显式指定真实目录即可：

```sh
export IGNITE_STDX_STATIC=$CANGJIE_HOME_STDX/darwin_aarch64_cjnative/static
```

## 5. 从零跑通 `hello`（macOS 实测序列）

```sh
export CANGJIE_HOME=/path/to/cangjie-sdk/<ver>/macos-arm64/cangjie
export CANGJIE_STDX_PATH=/path/to/cangjie-stdx/<ver>/macos-arm64   # stdx 1.2.x 布局，见第 2 节
export IGNITE_STDX_STATIC=/path/to/cangjie-stdx/<ver>/macos-arm64/darwin_aarch64_cjnative/static
export SDKROOT=$(xcrun --show-sdk-path)

./manual/samples/hello/run.sh
# 另一个终端：
curl -i http://127.0.0.1:18808/
# 期望：HTTP 200，正文 Hello Ignite <cjpm.toml 里的版本>
```

`run.sh` 会构建 `ignite` 包并就地启动样例；前台占住终端是预期行为，`Ctrl-C` 结束。

## 6. 错误 → 处置速查

| 报错片段 | 缺什么 | 处置 |
|---|---|---|
| `cannot locate Cangjie runtime lib dir` | `CANGJIE_HOME` | 设 `CANGJIE_HOME`，或设 `IGNITE_CJ_RUNTIME_LIB_DIR` |
| `can not find path '/cj_stdx_...'` | `CANGJIE_STDX_PATH` 未设 | 设 `CANGJIE_STDX_PATH` |
| `can not find path '<...>/darwin_*_cjnative/static/stdx'` | `CANGJIE_STDX_PATH` 未指向 stdx 1.2.x 的 `*_cjnative` 布局 | 见第 2 节 |
| `ld64.lld: error: library not found for -lSystem` | macOS 上缺 `SDKROOT` | `export SDKROOT=$(xcrun --show-sdk-path)` |
| `undefined symbol: _stdx.net...` | 样例链接期没有 stdx 静态库 | 设 `IGNITE_STDX_STATIC` |
| `cannot locate stdx static path` | 探测两个来源都没命中 | 设 `IGNITE_STDX_STATIC` 或 `CANGJIE_STDX_PATH` |

## 7. 怎么确认自己没跑偏

七条 Golden Path 样例有一条专门的闸门，会真起服务、真发请求、真断言响应：

```sh
scripts/ci/run-tiered-tests.sh --tier 4 --output-dir /tmp/ignite-sample-smoke
```

它覆盖 `hello` / `api` / `ignitekit` / `swagger` / `files` / `middleware` / `client`。**不要用「编译通过」代替这一步**——样例历史上出现过「编译全绿、返回的 JSON 却全是字面模板」这类缺陷，只有真跑真断言才抓得到。

`native_*_hardening/**` 与 `h2wire/**` 不在这个 tier 里：前者是稳定性 runner 依赖的 harness，后者是 preview 路径，都不属首跑入口。

## 8. 已知缺口

- 本文只覆盖 macOS arm64。Linux / Windows 的首跑路径仍未经本轮实测。
- `cjpm.toml` 的 `cjc-version` 声明与实际工具链版本不完全一致，属既有偏斜，未在本文范围内修。
- `README-ru.md` 尚未同步本文链接。
