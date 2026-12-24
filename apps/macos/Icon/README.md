# Errand 图标

记号：一笔写成的小写 e，勾的长边直接接进外环，表示事情办完，也是 Errand 的首字母。

| 文件 | 用途 |
|---|---|
| `errand-mark.svg` | 单色记号（黑），256 画布，线宽 28，圆头圆角 |
| `app-icon.svg` | App 图标母版，1024 画布，824 圆角方块（圆角 185），64 及以上尺寸用 |
| `app-icon-small.svg` | 小尺寸版，线宽 36，16 / 32 px 用 |
| `app-icon-dark.svg` | 深色版（深灰底、橙色记号），备用 |
| `AppIcon.icns` | 由上面两个母版渲染出的 16–1024 全套，`build-errand-app.sh` 打进 `Contents/Resources` |

颜色：橙 `#F2643A` → `#E0482A`（自上而下渐变），记号白色；深色版底 `#2A2D33` → `#1C1E22`，记号 `#FF7A4D`。

重新生成 icns：把两个母版按 16、32（用 small）和 64、128、256、512、1024 渲染成 PNG，放进 `AppIcon.iconset`（`icon_16x16.png`、`icon_16x16@2x.png` …），再 `iconutil -c icns AppIcon.iconset -o AppIcon.icns`。
