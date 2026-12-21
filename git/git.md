
# **GitHub PR Tools**

This repository provides Git shell functions for branch and commit workflows, plus pull request workflows using the GitHub CLI:

* `pr-create` — Create a pull request to an upstream repository with optional dynamic fork selection.

* `pr-review` — Review, approve, and optionally merge a pull request interactively.

* `sg branch -b <description>` — Create a task branch with an interactive branch type selection.

* `sg commit` — Create a commit from staged changes with an interactive commit type selection.


## **📦 Prerequisites**

Ensure the following tools are installed:

* [`git`](https://git-scm.com/)

* [`gh`](https://cli.github.com/) (GitHub CLI)

* [`fzf`](https://github.com/junegunn/fzf) (fuzzy finder)

* `jq` (JSON parser)

---

## **⚠️ Remote Naming Convention**

These tools expect your Git remotes to follow standard naming:

| Remote Name | Purpose |
| ----- | ----- |
| `origin` | Your personal fork of the repository |
| `upstream` | The main repository (where the PR will be sent) |

If `upstream` is not set, the script will fall back to `origin` as the upstream target.

To check or set your remotes:

`git remote -v`

`# To add upstream (if missing)`  
`git remote add upstream https://github.com/OWNER/REPO.git`


## **✨ Function: `pr-create`**

Creates a GitHub pull request from your fork (`origin`) to the upstream repository (`upstream`).

### **🔹 Usage**

`pr-create [-t]`

**Shikhartech**:  
If a branch name ends with `-{taskId}` (for example, `testBranch-123`), the pull request will automatically include that **task ID**, which will then be reflected in **TDMS**.
### **🔸 Options**

| Flag | Description |
| ----- | ----- |
| `-t` | Enables dynamic upstream selection using GitHub's fork list (via `gh api`) |

### **🧠 How It Works**

1. Verifies that you are in a Git repository.

2. Determines the upstream repository (`upstream` remote or falls back to `origin`).

3. If `-t` is passed, fetches the list of forks and lets you search and select the upstream repo via `fzf`. Press `Esc` to use the default repository.

4. Prompts you to search and select the base branch of the upstream to target. The menu shows recent commits for each branch; press `Esc` to cancel.

5. Pushes the current branch to your `origin`.

6. Creates a draft pull request using the GitHub CLI (`gh pr create`).

### **📌 Example**

`pr-create -t`

This will allow dynamic upstream selection before creating the PR.

---

## **✨ Function: `sg branch -b`**

Creates and checks out a task branch named `<type>/<task-id>-<description>`.

### **🔹 Usage**

`sg checkout -b <description>`

Choose `feature`, `bugfix`, or `hotfix` from the searchable `fzf` menu, then enter the TDMS task ID. The description is converted to lowercase and spaces or punctuation become hyphens.

### **📌 Example**

`sg branch -b Add login retry`

After selecting `feature` and entering task ID `12345`, the command creates and checks out `feature/12345-add-login-retry`.

---

## **✨ Function: `sg commit`**

Creates a commit from staged changes using the task ID in the current branch name.

### **🔹 Usage**

`sg commit`

Choose a commit type (`feat`, `fix`, `refactor`, `test`, `docs`, or `chore`) from the searchable `fzf` menu, then enter a title and description. The command previews the generated message and asks for confirmation before committing.

The current branch must follow `<type>/<task-id>-<description>`, and changes must already be staged with `git add`.

### **📌 Example**

On branch `feature/12345-add-login`, entering type `feat`, title `login`, and description `add retry handling` creates the message `12345:feat(login): add retry handling`.

---

## **✨ Function: `pr-review`**

Interactively reviews, approves, and optionally merges an open pull request.

### **🔹 Usage**

`pr-review`

### **🧠 How It Works**

1. Verifies you're in a Git repository and required tools are installed.

2. Fetches a list of open pull requests.

3. Presents the list via `fzf`, with previews of recent commits.

4. Approves the selected PR if not already approved.

5. Prompts for confirmation before merging.

### **📌 Example**


`pr-review`

Select a PR, review its commits, approve it (if needed), and optionally merge it.

---

## **⌨️ Interactive selection tips**

The `fzf` menus support typing to filter choices and using the arrow keys to move through results. Press `Enter` to select or `Esc` to cancel. The upstream repository menu uses the default repository when cancelled; cancelling the branch or PR menu stops that operation. The branch menu previews recent commits to help identify the right target.

---

## **🧪 Tested Environments**

* macOS 13+

* Ubuntu 22.04

* GitHub CLI version `2.x`

* Shells: `zsh`, `bash`

---

## **🛠 Troubleshooting**

* **`❌ Required command '...' not found`** — Make sure all dependencies are installed and available in your `$PATH`.

* **`❌ No branch selected`** — You exited `fzf` without picking a branch. Try again.

* **`gh: command not found`** — Install the GitHub CLI and authenticate with `gh auth login`.

---

## **🧑‍💻 Contributions**

Feel free to submit improvements or enhancements via PR. These tools are meant to streamline common PR workflows, especially in collaborative fork-based repositories.

