# Project guidelines

- This is a standalone desktop Godot application. Do not use HTML or web technologies.
- Keep scope minimal and proportional to the user's request. Ask before adding unrelated features.
- Before any tests or validation, ask the user to choose "Testar" or "Não testar" and wait for explicit authorization. Do not launch the application, run smoke checks, or capture screenshots automatically. Exporting the requested executable is a build step, not authorization to test it.
- Do not interact with Git or remote repositories.
- Explain the purpose, expected effects, and permission needs of commands in progress updates so approval prompts have context.
- Always export updates directly to `RoomBuilder.exe`, replacing the existing executable. Never create alternate or versioned `.exe` files.
- Prioritize usability over explanatory copy. Keep interface labels and help concise and task-focused; the shortcuts help window should list only software shortcuts, not function descriptions or a general manual.
- Use one-word labels where practical. The shortcuts help must list the full shortcut set as terse key/action pairs; never replace it with prose or only example shortcuts.
