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
3. `stdx` 的目录布局必须与 `cjpm.toml` 里 pinned 的 `lisi` 一致。

第 3 条是当前最容易被卡住的地方，见下一节。

## 2. 已知的 stdx 目录名不匹配

`cjpm.toml` 固定的依赖 `lisi` 在自己的配置里声明：

```
${CANGJIE_STDX_PATH}/cj_stdx_darwin_aarch64_llvm/static/stdx
```

而仓颉 stdx `1.2.0.1` 实装的目录名是：

```
${CANGJIE_STDX_PATH}/darwin_aarch64_cjnative/static/stdx
```

两者对不上时，`cjpm build` 会在依赖解析阶段就失败，报：

```
Error: can not find path '<...>/cj_stdx_darwin_aarch64_llvm/static/stdx' which is listed in
       'target.aarch64-apple-darwin.bin-dependencies' field at
       ~/.cjpm/git/lisi/<sha>/cjpm.toml
Error: cjpm build failed
```

如果 `CANGJIE_STDX_PATH` 根本没设，路径会插值成空串，报错变成 `can not find path '/cj_stdx_...'`——这是同一个问题的两种表现。

处置（二选一）：

- **A. 用与 lisi 匹配的 stdx 版本**（推荐给对外用户）。这是干净解，也是发布基线该有的样子。
- **B. 在仓库外做一层目录别名**（仅本地开发）。两个名字都指向真实的 `static/stdx`：

```sh
REAL=$CANGJIE_STDX_PATH/darwin_aarch64_cjnative/static/stdx
SHIM=$HOME/.cache/ignite-stdx-compat/macos-arm64
for name in darwin_aarch64_cjnative cj_stdx_darwin_aarch64_llvm; do
  mkdir -p "$SHIM/$name/static"
  ln -sfn "$REAL" "$SHIM/$name/static/stdx"
done
export CANGJIE_STDX_PATH="$SHIM"
```

**注意**：别名目录里 `stdx` 必须是符号链接，不要改成实体目录再把内容逐个链接进去。样例 runner 会用 `find` 收集静态库，实体目录会让它下钻，进而触发另一条报错：`root package 'lisi' imports package 'stdx.crypto.keys' ... not added as a dependency`。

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

样例 runner 的探测顺序是：`IGNITE_STDX_STATIC` → `CANGJIE_STDX_PATH`。当 `CANGJIE_STDX_PATH` 指向第 2 节那种别名目录时，探测能命中链接名（`cj_stdx_*_llvm`），但收集静态库可能拿不到东西。此时显式指定真实目录即可：

```sh
export IGNITE_STDX_STATIC=$CANGJIE_HOME_STDX/darwin_aarch64_cjnative/static
```

## 5. 从零跑通 `hello`（macOS 实测序列）

```sh
export CANGJIE_HOME=/path/to/cangjie-sdk/<ver>/macos-arm64/cangjie
export CANGJIE_STDX_PATH=/path/to/cangjie-stdx/<ver>/macos-arm64   # 需与 pinned lisi 匹配，见第 2 节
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
| `can not find path '<...>/cj_stdx_*_llvm/static/stdx'` | stdx 目录名与 lisi 不匹配 | 见第 2 节 |
| `root package 'lisi' imports package 'stdx.crypto.keys'` | 别名目录被做成了实体目录 | 改成符号链接（见第 2 节注意事项） |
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
