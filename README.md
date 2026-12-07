# ChartCal

在 macOS 上用 **Apple Core Image RAW 9** 解码 iPhone ProRAW（DNG），自动识别画面里的 X-Rite ColorChecker Classic，
拟合 3×4 色彩校正矩阵，批量导出校正后的照片。

- 自动找色卡；找不到时手点四个角即可
- 两种输出：`照片观感`（接近相机成片）与 `色度还原`（不加色调映射，色卡 ΔE 最低）
- 批量校正与导出、配置库复用（同一光照下的一组照片套同一个矩阵）
- 原生 Swift + AppKit，无第三方依赖

![ChartCal](docs/screenshot.jpg)

## 运行

```bash
open ChartCal.command        # 首次会自动编译（约 1 分钟）
```

或把照片直接拖到 `ChartCal.command` 上：`./ChartCal.command ~/Downloads/IMG_7509.DNG`
（仓库自带一张合成示意图 `docs/sample.png`，可以直接拖进去试）

环境要求：macOS 13+，已执行 `xcode-select --install`。

## 许可

MIT

[![](https://img.shields.io/badge/powered_by-dsh-4D6BFE?style=flat-square&logo=deepseek&logoColor=white)](https://github.com/deepseek-ai/deepseek-harness)
