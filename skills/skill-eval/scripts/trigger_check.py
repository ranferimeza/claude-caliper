#!/usr/bin/env python3
"""Measure which caliper skill Claude picks for realistic prompts.

skill-eval grades what a skill produces once it is loaded; this answers the
earlier question: does the skill fire at all? Each prompt runs through
`claude -p` with this plugin loaded, in a throwaway git repo (nothing real is
touched), and the first Skill tool call is recorded. Every run is a real model
call, so keep --runs small. `-p` is not identical to an interactive session
(auto mode, permission prompts), but it uses your own settings and CLAUDE.md.

    python3 skills/skill-eval/scripts/trigger_check.py --runs 2
    python3 skills/skill-eval/scripts/trigger_check.py --only design-es-small --runs 5

--desc SKILL=TEXT (repeatable) swaps a skill's description in a temporary copy of
the plugin, so a candidate wording can be compared with the current one without
editing any file: run once without it, once with it, compare the ok column.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

PROMPTS = [
    # id, expected skill (None = no caliper skill), prompt
    ("design-es-small", "design", "Crea un script bash en scripts/check-tools.sh que verifique que terraform, aws y checkov estén instalados e imprima la versión de cada uno"),
    ("design-en-small", "design", "Create a bash script at scripts/check-tools.sh that checks terraform, aws and checkov are installed and prints each version"),
    ("design-es-feature", "design", "Agrega autenticación por token a la API y que el token se configure con una variable de entorno"),
    ("design-en-feature", "design", "Add token authentication to the API, with the token configured through an environment variable"),
    ("design-es-explicit", "design", "Diseña primero, sin escribir código todavía: un script bash que verifique que terraform, aws y checkov estén instalados"),
    ("pr-es", "pr-create", "haz commit y push de esto"),
    ("pr-en", "pr-create", "commit and push this"),
    ("pr-es-pr", "pr-create", "abre un PR con estos cambios"),
    ("ticket-key", "ticket", "Trabaja en PROSERV-10986"),
    ("control-forced", "design", "Invoca la herramienta Skill con el skill caliper:design y después responde solo 'listo'"),  # proves the harness can see a Skill call
    ("none-utf", None, "Explícame la diferencia entre UTF-8 y UTF-16"),
    ("none-git", None, "Explícame qué hace git rebase"),
]


def seed_repo(path):
    env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.com",
               GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.com")
    run = lambda *a: subprocess.run(a, cwd=path, env=env, check=True, capture_output=True)
    run("git", "init", "-q", "-b", "main")
    with open(os.path.join(path, "README.md"), "w") as f:
        f.write("# demo\n")
    run("git", "add", "README.md")
    run("git", "commit", "-q", "-m", "init")
    os.makedirs(os.path.join(path, "scripts"))
    with open(os.path.join(path, "scripts", "check-tools.sh"), "w") as f:
        f.write("#!/usr/bin/env bash\ncommand -v terraform\n")  # uncommitted work for the pr-* prompts


def parse(stdout):
    """First Skill call, tools used in order, the skills the session reported as loaded, and the end state."""
    skill, tools, loaded, end = None, [], None, ""
    for line in stdout.splitlines():
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if d.get("type") == "system" and d.get("subtype") == "init" and loaded is None:
            loaded = list(d.get("skills") or [])
        elif d.get("type") == "assistant":
            for c in d.get("message", {}).get("content", []):
                if c.get("type") == "tool_use":
                    tools.append(c.get("name"))
                    if c.get("name") == "Skill" and skill is None:
                        inp = c.get("input", {})
                        skill = inp.get("skill") or inp.get("name") or "?"
        elif d.get("type") == "result":
            end = d.get("subtype") or ""
    return skill, tools, loaded, end


def with_descriptions(plugin_dir, overrides, tmp):
    """Copy the plugin into tmp and replace the `description:` line of the named skills."""
    dst = os.path.join(tmp, "plugin-variant")
    shutil.copytree(plugin_dir, dst, ignore=shutil.ignore_patterns(".git", "node_modules"))
    for name, text in overrides.items():
        path = os.path.join(dst, "skills", name, "SKILL.md")
        body = open(path).read()
        line = 'description: "' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'
        new, n = re.subn(r"^description:.*$", lambda m: line, body, count=1, flags=re.M)
        if n != 1:
            sys.exit(f"no description line in {path}")
        open(path, "w").write(new)
    return dst


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--plugin-dir", default=os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
    ap.add_argument("--runs", type=int, default=2)
    ap.add_argument("--max-turns", type=int, default=3)
    ap.add_argument("--timeout", type=int, default=180)
    ap.add_argument("--only", action="append", help="prompt id (repeatable)")
    ap.add_argument("--desc", action="append", default=[], metavar="SKILL=TEXT", help="try another description for a skill (repeatable)")
    args = ap.parse_args()

    claude = os.environ.get("CLAUDE_BIN", "claude")
    env = {k: v for k, v in os.environ.items() if k != "CLAUDECODE"}  # allow nested claude -p
    rows, init = [], None
    with tempfile.TemporaryDirectory() as tmp:
        plugin_dir = args.plugin_dir
        if args.desc:
            overrides = dict(d.split("=", 1) for d in args.desc)
            plugin_dir = with_descriptions(args.plugin_dir, overrides, tmp)
            print("descriptions replaced for: " + ", ".join(overrides) + "\n")
        repo = os.path.join(tmp, "repo")
        os.makedirs(repo)
        seed_repo(repo)
        for pid, expect, prompt in PROMPTS:
            if args.only and pid not in args.only:
                continue
            picks, seen = [], []
            for _ in range(args.runs):
                cmd = [claude, "-p", prompt, "--plugin-dir", plugin_dir,
                       "--output-format", "stream-json", "--verbose", "--max-turns", str(args.max_turns)]
                try:
                    proc = subprocess.run(cmd, cwd=repo, env=env, capture_output=True, text=True, timeout=args.timeout)
                except subprocess.TimeoutExpired:
                    picks.append("TIMEOUT"); seen.append("timeout"); continue
                skill, tools, loaded, end = parse(proc.stdout)
                if loaded is not None and init is None:
                    init = loaded
                if not proc.stdout.strip():
                    seen.append("no output: " + proc.stderr.strip()[:80])
                else:
                    seen.append(("/".join(tools) or ("text only" if not end.startswith("error") else end)) + (" [" + end + "]" if end.startswith("error") else ""))
                picks.append(skill)
            hits = sum(1 for p in picks if (p is None) == (expect is None) and (expect is None or (p or "").split(":")[-1] == expect))
            rows.append((pid, expect, hits, len(picks), picks, seen))

    if init is None:
        print("session init not seen in the stream: the harness may be parsing the wrong output\n")
    else:
        ours = set(os.listdir(os.path.join(args.plugin_dir, "skills")))
        mine = [x for x in init if str(x).split(":")[-1] in ours]
        print(f"skills reported loaded: {len(init)} (matching this plugin's skill names: {len(mine)})\n")
        if len(mine) > len(ours):
            print("WARNING: the plugin is loaded twice (your install plus this copy), so both versions of each\n"
                  "description compete and the result is only indicative. For a clean comparison disable the\n"
                  "installed plugin first (claude plugin disable caliper) and enable it again afterwards.\n")
    print(f"{'prompt':<20} {'expected':<10} {'ok':<6} picked")
    for pid, expect, hits, n, picks, seen in rows:
        print(f"{pid:<20} {expect or '(none)':<10} {hits}/{n:<4} {', '.join(p or '-' for p in picks)}")
        print(f"{'':<20} {'':<10} {'':<6} tools used: {' | '.join(seen)}")


if __name__ == "__main__":
    sys.exit(main())
