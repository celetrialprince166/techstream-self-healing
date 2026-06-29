---
name: quality-gates
description: Configures and enforces TechStream's code quality standards — Ruff + flake8 for Python (pyproject.toml), ESLint + Prettier for TypeScript (.eslintrc.json + .prettierrc), mypy type checking, pre-commit hooks (.pre-commit-config.yaml), cyclomatic complexity limits (≤10), and a quality scorecard. All gates also run in GitHub Actions CI to block merges that fall below thresholds. Use when setting up linting, formatting, pre-commit hooks, type checking, or producing a quality scorecard.
---

# Quality gates

Code quality is enforced at three layers: the developer's IDE (configs), the pre-commit
hook (local enforcement before push), and GitHub Actions CI (the merge gate).

## Configuration files to create/maintain

### `pyproject.toml` (Python — single source of truth)
```toml
[tool.ruff]
line-length = 120
target-version = "py312"
select = [
  "E",    # pycodestyle errors
  "W",    # pycodestyle warnings
  "F",    # pyflakes
  "I",    # isort
  "B",    # flake8-bugbear
  "C90",  # mccabe complexity
  "S",    # bandit (security)
  "UP",   # pyupgrade
]
ignore = ["E501"]  # line-length handled by formatter

[tool.ruff.mccabe]
max-complexity = 10

[tool.ruff.per-file-ignores]
"*/migrations/*.py" = ["ALL"]
"*/tests/*.py" = ["S101", "S106", "S105"]

[tool.ruff.isort]
known-first-party = ["table_tennis_app"]

[tool.mypy]
python_version = "3.12"
ignore_missing_imports = true
warn_unused_ignores = true
warn_return_any = false
no_implicit_optional = true

[[tool.mypy.overrides]]
module = "*.migrations.*"
ignore_errors = true

[tool.pytest.ini_options]
DJANGO_SETTINGS_MODULE = "table_tennis_app.settings"
addopts = "--cov=. --cov-fail-under=70 --cov-report=xml --cov-branch"
testpaths = ["."]

[tool.bandit]
exclude_dirs = ["*/migrations", "*/tests"]
severity = "medium"
confidence = "medium"
```

### `.eslintrc.json` (TypeScript/Angular)
```json
{
  "root": true,
  "ignorePatterns": ["projects/**/*"],
  "overrides": [
    {
      "files": ["*.ts"],
      "extends": [
        "eslint:recommended",
        "plugin:@typescript-eslint/recommended",
        "plugin:@angular-eslint/recommended",
        "plugin:security/recommended"
      ],
      "rules": {
        "no-unused-vars": "error",
        "no-console": ["warn", { "allow": ["warn", "error"] }],
        "@typescript-eslint/no-explicit-any": "warn",
        "@typescript-eslint/no-unused-vars": "error",
        "complexity": ["warn", 10],
        "max-lines": ["warn", { "max": 500, "skipBlankLines": true }]
      }
    },
    {
      "files": ["*.html"],
      "extends": ["plugin:@angular-eslint/template/recommended"]
    }
  ]
}
```

### `.prettierrc`
```json
{
  "semi": true,
  "singleQuote": true,
  "printWidth": 120,
  "tabWidth": 2,
  "trailingComma": "es5",
  "bracketSpacing": true,
  "arrowParens": "always"
}
```

### `.pre-commit-config.yaml`
```yaml
repos:
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v4.6.0
    hooks:
      - id: trailing-whitespace
      - id: end-of-file-fixer
      - id: check-yaml
      - id: check-json
      - id: check-merge-conflict
      - id: detect-private-key
      - id: check-added-large-files
        args: ['--maxkb=500']

  - repo: https://github.com/gitleaks/gitleaks
    rev: v8.18.4
    hooks:
      - id: gitleaks

  - repo: https://github.com/astral-sh/ruff-pre-commit
    rev: v0.4.0
    hooks:
      - id: ruff
        args: [--fix, --exit-non-zero-on-fix]
      - id: ruff-format

  - repo: https://github.com/PyCQA/bandit
    rev: 1.7.8
    hooks:
      - id: bandit
        args: ["-r", "apps/backend/backend", "--severity-level", "medium", "-x", "*/tests/*,*/migrations/*"]

  - repo: https://github.com/pre-commit/mirrors-prettier
    rev: v3.1.0
    hooks:
      - id: prettier
        files: \.(ts|html|scss|css|json|yaml|yml|md)$
        exclude: dist/|node_modules/|coverage/
```

## Quality scorecard template

After running all tools, produce this scorecard:

```
TechStream Quality Scorecard — <date>
═══════════════════════════════════════════════════════════
Module                  Lint errors  Type errors  Coverage  Complexity  Status
─────────────────────────────────────────────────────────────────────────────
backend/users               0            0          78%        ≤10       ✅
backend/matches             2            1          61%        12        ❌
backend/ratings             0            0          82%        ≤10       ✅
backend/tournaments         0            3          55%        14        ❌
frontend/app                0            0          63%         -        ✅
─────────────────────────────────────────────────────────────────────────────
Overall                     2            4          68%          -        ❌
Blocking items: 2 lint errors (matches), coverage < 70% (tournaments, matches)
```

## Top-complexity functions to target (example)
```
1. tournament_bracket_generator() — complexity 18  → split into phases
2. calculate_standings() — complexity 14           → extract helper functions
3. match_result_handler() — complexity 12          → separate validation from persistence
```

## Developer setup

```bash
# Install pre-commit once per workstation:
pip install pre-commit
pre-commit install       # installs hooks into .git/hooks/pre-commit
pre-commit run --all-files   # run against all files for the first time
```

## CI integration

All quality tools also run in GitHub Actions (`ci-backend.yml`, `ci-frontend.yml`).
Pre-commit is a local convenience; CI is the authoritative gate.
A PR with `--max-warnings 0` ESLint failures or Ruff errors will not merge.

## Done when
- `pyproject.toml` has `[tool.ruff]`, `[tool.mypy]`, `[tool.bandit]` configured.
- `.eslintrc.json` and `.prettierrc` exist in `apps/frontend/`.
- `.pre-commit-config.yaml` is committed and `pre-commit install` instructions are in the README.
- Quality scorecard produced with zero blocking issues (or issues tracked as GitHub issues).
