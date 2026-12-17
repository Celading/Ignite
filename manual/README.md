# Ignite 0.9.0 Manual

`manual/` 是当前仓库的公开文档中枢，用来承接根 README 之后的正文与样例说明。

从旧版本升级请先阅读[中间件迁移说明](docs-md/middleware-hardening.md)。

## 推荐阅读顺序

1. [`../README.md`](../README.md)
2. [`docs-md/first-run-environment.md`](docs-md/first-run-environment.md)（跑不起来时先看这份）
3. [`docs-md/README.md`](docs-md/README.md)
4. [`samples/README.md`](samples/README.md)
5. [`../CHANGELOG.MD`](../CHANGELOG.MD) / [`../CHANGELOG-en.MD`](../CHANGELOG-en.MD)

## 各入口负责什么

- 根 `README.md`：项目门面、价值主张、平台口径、总入口分流。
- `manual/docs-md/`：`0.9.0` 中文正文主入口，也是后续 `docs-web` 的内容源稿。
- `manual/samples/`：可运行路径，帮助你按顺序验证 Ignite 的公开能力。
- `CHANGELOG*`：阶段时间线、版本收口与公开变动记录。

## 公开边界

- `manual/` 只放公开面向的文档，不承接归档实验或维护者私有流程。
- 如果公开表达和内部表达不同，以根 README、`manual/` 与 `CHANGELOG*` 为准。
- 本目录不负责定义新的技术承诺，只负责把当前已经公开确认的能力讲清楚。
- `0.9.0` 的 native H1/H2、TLS 回滚与流式 JSON 边界统一从 [`docs-md/ig0800-preview.md`](docs-md/ig0800-preview.md) 进入。
- 需要逐项核对交付状态时看 [`docs-md/capability-matrix-0800.md`](docs-md/capability-matrix-0800.md)，查新增签名看 [`docs-md/api-0800.md`](docs-md/api-0800.md)。
- 从 `0.7.7` 升级时按 [`docs-md/migration-0700-to-0800.md`](docs-md/migration-0700-to-0800.md) 执行，不要直接打开所有 Preview 选项。

## docs-md 与 docs-web 的关系

- `docs-md` 是正文源。
- `docs-web` 维护网站路由到正文源稿的公开映射。
- 网站内容直接从 `docs-md` 抽取，不反向定义 `docs-md` 的技术承诺。
