# 固化主标识 Riley Continuum 资产与品牌使用文档

- 时间：2026-12-23。Issue：未关联；按人工确认的交付范围，本轮仅落盘设计资产与使用文档，暂不新建或更新 GitHub Issue，亦未修改根 `README.md`。
- 根据人工选定的 `01 · Riley Continuum（连续折曲）` 主标志及全套四组版画色系（`klein` 克莱因靛、`ikeda` 池田单色、`cruzdiez` 物理朱砂、`turrell` 特瑞尔青），我新增了仅依赖 Python 标准库的确定性生成脚本 `assets/brand/generate.py`（支持 `--check` 一致性校验），生成并固化 18 份独立 SVG 资产：`mark/` 下 8 份深浅图形标、`lockup/` 下 8 份 `288×96` 横版图形字标、`logo-mono.svg`（`currentColor` 纯单色轮廓版）以及 `favicon.svg`（`120×120` 深色圆角底座并略增光学线宽以适配 `16px/32px` 缩放）。
- 我用 `qlmanage` 对全部 18 份产物的深浅底色、缩略尺寸及横版边界对齐做了拼版栅格化目视检查：发现初版横版字标 `360×96` 右侧留白偏宽，随后收敛至 `288×96` 并在 `favicon.svg` 补充低透明度暗色外描边，重新生成后再次核验。随后编写使用文档 `docs/brand.md`，记录几何构造、资产目录、四套色系色值、GitHub `<picture>` 自适应与前端接入示例、位图导出命令及参数化校验方式。
- 我实际执行了 `python3 assets/brand/generate.py --check`（18 份 SVG 全部匹配）、Python `xml.etree.ElementTree` 解析全部 18 份 SVG、文档相对路径存在性检查，以及 `awk` 行末空白检查，全部通过。本轮不涉及状态语义或业务代码，未运行 Rust、TLC、DST，亦未执行独立 Agent 审核。
- 下一步如需在仓库首页展示或进入正式品牌发布流程，可建立对应 GitHub Issue 并将本轮及前期 `docs/runs/unlinked/logo-*.md` 留档链接至该 Issue，再按 `docs/brand.md` 示例更新 `README.md`。
