---
name: skill-creator
description: 创建、更新或优化相月（Phase）的可复用 Skill。当用户希望把一段流程、提示词或脚本沉淀为 Skill，或修改现有 Skill 时使用。
---

# Skill Creator

Skill 是存放在 `/skills/<slug>/` 下的目录，核心入口为 `SKILL.md`（YAML frontmatter + Markdown 正文），可按需附带辅助文件。已启用 Skill 的名称和简介会出现在上下文中，需要时再通过 `read_skill` 读取正文。

## 目录规范

```text
/skills/<slug>/
├── SKILL.md           # 必须，包含 name 与 description frontmatter
├── references/        # 可选，按需读取的详细参考文档
├── scripts/           # 可选，可执行辅助脚本
└── assets/            # 可选，输出模板或素材
```

- `name`：简短清晰的名称（1–100 字符），建议用小写字母、数字和连字符（如 `weekly-report`）。
- `description`：1–1024 字符，写清楚「做什么」和「什么时候触发」，方便模型准确匹配。
- 正文保持精炼聚焦，冗长的规范、表格或示例拆分到 `references/` 并在 `SKILL.md` 中用相对路径链接说明何时读取。

## 创建与修改方式

1. **纯文本或少量参考文件**：直接调用 `manage_skill`（`action: "create"` 或 `"update"`），传入 `name`、`description`、`body` 以及可选的 `files` 数组。宿主会自动生成合法 frontmatter 并绑定到当前助手。
2. **包含脚本或需要本地验证的 Skill**：
   - 先用 `manage_skill(create)` 建立目录，或直接用 `write_file` / `edit_file` 在 `/skills/<slug>/` 下编写 `SKILL.md` 与 `scripts/`；
   - 如果 Ubuntu 环境可用，通过 `shell` 直接运行 `/skills/<slug>/scripts/...` 验证脚本和依赖；
   - 完成后如直接改过磁盘文件，可调用 `manage_skill(action: "list")` 或 `manage_skill(action: "set_enabled", name: "<slug>", bindToAssistant: true)` 确认已同步并启用。
3. **从已有目录或 GitHub 导入**：使用 `manage_skill(action: "import_dir")` 或 `manage_skill(action: "import_github")`。

## 检查清单

- 先调用 `manage_skill(action: "list")` 检查是否已有同名或功能重叠的 Skill。
- `SKILL.md` 开头包含完整的 `---` frontmatter，且 `name` 与 `description` 非空。
- `SKILL.md` 中引用的 `references/`、`scripts/`、`assets/` 路径与实际文件一致。
- 如含脚本，标明所需运行时（如 Python / Node.js），并在可用环境中至少运行验证一次。
