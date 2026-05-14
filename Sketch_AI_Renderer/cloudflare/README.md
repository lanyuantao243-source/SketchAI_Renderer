# SketchAI Renderer Cloudflare Worker 部署说明

## 1. Worker 文件

把 `cloudflare/worker.js` 的全部内容复制到 Cloudflare Worker 在线编辑器中。

## 2. 必填环境变量

在 Cloudflare Worker 的 Settings / Variables 中添加：

- `UPSTREAM_URL`
  - 真正第三方 API 的完整生成接口地址。
  - 示例：`https://api.example.com/v1/images/generations`

- `UPSTREAM_API_KEY`
  - 真正第三方 API Key。
  - 建议设置为 Secret，不要写死在代码里。

- `BETA_CODES`
  - 允许使用插件的内测码，多个用英文逗号分隔。
  - 示例：`BETA-2026-XY,TEST-VIP-123,FRIEND-666`

## 3. 可选环境变量

- `UPSTREAM_MODEL`
  - 如果你的上游模型固定，可以填模型名。
  - 示例：`gpt-image-2` / `fal-ai/flux-pro/kontext` / `nanobanbanpro`

- `UPSTREAM_AUTH_SCHEME`
  - 上游 API 鉴权前缀。
  - 常用：`Bearer`、`Key`、`none`
  - 默认：`Bearer`

- `UPSTREAM_AUTH_HEADER`
  - 上游 API 鉴权 header。
  - 默认：`Authorization`
  - 如果上游要求 `X-API-Key`，就填 `X-API-Key`

- `IMAGE_AS_DATA_URL`
  - 如果上游图生图要求 `image_url: data:image/png;base64,...`，填 `true`。

- `NEGATIVE_PROMPT`
  - 如果你想覆盖默认负面提示词，可以填这个。

## 4. 插件里怎么填

插件 API 地址填 Worker 地址，例如：

`https://gentle-bar-a502.lanyu...workers.dev/`

插件 API Key 填你的内测码，例如：

`BETA-2026-XY`

不要把真正第三方 API Key 填到插件里，真正 API Key 放在 Worker 的 `UPSTREAM_API_KEY`。

## 5. Worker 会做什么

- 只允许 `POST` 和 `OPTIONS`
- 校验内测码
- 自动拼接建筑约束系统提示词
- 自动添加 `negative_prompt`
- 转发到真正第三方 API
- 把上游响应原样返回给插件
