pr-create() {
  # Parse command-line arguments
  use_dynamic_upstream=false
  while [[ "$1" != "" ]]; do
    case $1 in
      -t ) use_dynamic_upstream=true ;;  # Enable dynamic upstream selection via -t
      * ) echo "❌ Unknown option: $1"; return 1 ;;  # Handle unknown flags
    esac
    shift
  done

  # Ensure inside a Git repository
  if ! git rev-parse --is-inside-work-tree &>/dev/null; then
    echo "❌ Not inside a Git repository"
    return 1
  fi

  # Extract GitHub repo path (user/repo) from origin remote
  originPath=$(git remote get-url origin | sed -E 's|.*github\.com[:/]([^/]+/[^/.]+)(\.git)?$|\1|')
  userName=${originPath%%/*}

  # Determine upstream remote or fall back to origin
  if git remote | grep -q '^upstream$'; then
    repo_path=$(git remote get-url upstream | sed -E 's|.*github\.com[:/]([^/]+/[^/.]+)(\.git)?$|\1|')
    upName="upstream"
  else
    repo_path="$originPath"
    upName="origin"
  fi

  # Check that repo path was successfully determined
  if [[ -z "$repo_path" ]]; then
    echo "❌ Could not determine repository path"
    return 1
  fi

  # Parse owner and repo from path
  owner="${repo_path%%/*}"
  repo="${repo_path#*/}"
  upOwner="$owner"

  # If -t is passed, dynamically fetch and choose upstream fork
  if $use_dynamic_upstream; then
    echo "Current repo detected: $owner/$repo"
    echo "Fetching list of upstream forks (this may take a moment)..."

    forks=$(gh api repos/"$upOwner"/"$repo"/forks --paginate --jq '.[].full_name')
    forks="$upOwner/$repo"$'\n'"$forks"  # Add upstream as default option

    # Prompt user to choose an upstream repo
    selected_upstream=$(echo "$forks" | fzf --prompt="Select upstream repo for PR (default: $upOwner/$repo): " --height=40% --reverse --border --select-1 --exit-0)

    # Default to original upstream if none selected
    if [[ -z "$selected_upstream" ]]; then
      selected_upstream="$upOwner/$repo"
    fi
  else
    selected_upstream="$upOwner/$repo"
  fi

  echo "Selected upstream repo: $selected_upstream"

  # Extract owner and repo name
  selected_owner=$(echo "$selected_upstream" | cut -d'/' -f1)
  selected_repo=$(echo "$selected_upstream" | cut -d'/' -f2)

  # Build canonical HTTPS URL
  https_url="https://github.com/$selected_upstream.git"

  # Helper: normalize URL (remove protocol differences and optional .git)
  normalize_url() {
    url="$1"
    # Remove protocol prefix
    url=${url#git@github.com:}
    url=${url#https://github.com/}
    # Remove optional .git suffix
    url=${url%.git}
    echo "$url"
  }

  selected_normalized=$(normalize_url "$https_url")

  # Flag for found remote
  found_remote_name=""

  # Iterate through all remotes to check if URL already exists
  while read -r remote_name remote_url _; do
    remote_normalized=$(normalize_url "$remote_url")
    if [[ "$remote_normalized" == "$selected_normalized" ]]; then
      found_remote_name="$remote_name"
      break
    fi
  done < <(git remote -v)

  if [[ -n "$found_remote_name" ]]; then
    echo "Remote for '$selected_upstream' already exists as '$found_remote_name'."
    selected_owner="$found_remote_name"
  else
    # Avoid clashing with reserved names
    if [[ "$selected_owner" != "origin" && "$selected_owner" != "upstream" ]]; then
      echo "Adding new remote '$selected_owner' -> $https_url"
      git remote add "$selected_owner" "$https_url"
    else
      echo "Skipping creation of '$selected_owner' (reserved name)."
    fi
  fi

  echo "Using remote: $selected_owner"


  # Get the current branch name, default to 'main' if not found
  current_branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
  head_branch=${current_branch:-main}

  echo "Fetching branches from $selected_upstream..."

  # Fetch branches from upstream or selected remote
  if [[ "$selected_owner" == "upstream" ]]; then
    echo "Fetching all branches from upstream..."
    git fetch upstream &>/dev/null
  else
    if [[ -n "$head_branch" ]]; then
      echo "Fetching branch '$head_branch' from remote '$selected_owner'..."
      git fetch "$selected_owner" "$head_branch" &>/dev/null
    else
      echo "No head branch specified. Fetching all branches from '$selected_owner'..."
      git fetch "$selected_owner main" &>/dev/null
    fi
  fi

  # List available remote branches from upstream
  branches=$(git branch -r | grep "$selected_owner/" | sed "s| *$selected_owner/||" | sort -u)

  # Suggest current branch or fallback to 'main' as default
  if echo "$branches" | grep -qx "$current_branch"; then
    default_selection="$current_branch"
  elif [[ "$current_branch" == stg* ]]; then
      default_selection="staging"
  elif [[ "$current_branch" == dev* ]]; then
    default_selection="development"
  else
    default_selection="main"
  fi

  # Prompt user to choose a base branch from upstream
  base_branch=$(echo "$branches" | fzf \
    --prompt="Select $selected_upstream base branch: " \
    --height=40% \
    --reverse \
    --border \
    --preview="git log $selected_owner/{} --oneline -n 5" \
    --query="$default_selection")

  # Abort if no base branch selected
  if [[ -z "$base_branch" ]]; then
    echo "❌ No branch selected. Aborting."
    return 1
  fi

  # Push current branch to origin before PR
  echo "Pushing to origin/$head_branch..."
  git push origin "$head_branch" || return 1

  # Extract the ticket ID from the branch name if it ends with -<number>
  if [[ "$head_branch" =~ -([0-9]+)$ ]]; then
    ticket_id="${match[1]}"
    pr_body="tid-${ticket_id}"
  else
    pr_body="aa"
  fi

  # Create PR targeting base branch of selected upstream repo
  echo "Creating PR from ${selected_upstream%%/*}:$base_branch --head $userName:$head_branch"
  # echo "gh pr create --base ${selected_upstream%%/*}:$base_branch --head $userName:$head_branch --body $pr_body --label $default_selection -w"
  gh pr create --base "${selected_upstream%%/*}:$base_branch" --head "$userName:$head_branch" --body "$pr_body" --label "$default_selection" -w
}

pr-review() {
  # Check required CLI tools
  for cmd in git gh fzf jq; do
    if ! command -v $cmd &>/dev/null; then
      echo "❌ Required command '$cmd' not found. Please install it."
      return 1
    fi
  done

  # Confirm inside a Git repo
  if ! git rev-parse --is-inside-work-tree &>/dev/null; then
    echo "❌ Not inside a Git repository"
    return 1
  fi

  echo "Fetching open pull requests..."

  # List open PRs with number, title, and author
  pr_list=$(gh pr list --state open --limit 100 --json number,title,author \
    --template '{{range .}}{{.number}}\t{{.title}} [{{.author.login}}]{{"\n"}}{{end}}')

  # Exit early if no PRs found
  if [[ -z "$pr_list" ]]; then
    echo "✅ No open pull requests found."
    return 0
  fi

  # Prompt user to select a PR to review
  selected=$(echo "$pr_list" | \
    fzf --prompt="Select PR to approve: " \
        --header="Enter to approve, Esc to cancel" \
        --height=40% \
        --reverse \
        --border \
        --preview='gh pr view {1} --json commits --jq ".commits[] | \"\(.oid[0:7]) - \(.messageHeadline)\""')

  # Exit if no PR selected
  if [[ -z "$selected" ]]; then
    echo "❌ No PR selected. Aborting."
    return 1
  fi

  # Extract PR number from selection
  pr_number=$(echo "$selected" | cut -f1)

  echo "🔍 Checking if PR #$pr_number is already approved..."

  # Check if the PR already has an approval
  is_approved=$(gh pr view "$pr_number" --json reviews \
    --jq '.reviews | map(select(.state == "APPROVED")) | length')

  if [[ "$is_approved" -gt 0 ]]; then
    echo "✅ PR #$pr_number is already approved."
  else
    # Ask user for approval confirmation
    read "? Do you want to approve PR #$pr_number? [y/N] " confirm
    if [[ "$confirm" != [yY] ]]; then
      echo "❌ Aborting."
      echo "✅ PR #$pr_number not approved."
      return 1
    fi

    # Approve the PR
    echo "🔏 Approving PR #$pr_number..."
    if ! gh pr review --approve "$pr_number"; then
      echo "❌ Failed to approve PR."
      return 1
    fi
    echo "✅ PR #$pr_number approved."
  fi

  # Retrieve PR title and base branch
  pr_meta=$(gh pr view "$pr_number" --json title,baseRefName \
    --jq '{title, base: .baseRefName}')

  pr_title=$(echo "$pr_meta" | jq -r .title)
  pr_base=$(echo "$pr_meta" | jq -r .base)

  echo ""
  # Confirm merge
  echo -n "🟢 Merge PR #$pr_number: \"$pr_title\" → base: $pr_base? [y/N]: "
  read should_merge

  if [[ "$should_merge" =~ ^[Yy]$ ]]; then
    echo "🔃 Merging PR #$pr_number..."
    if gh pr merge "$pr_number" --merge; then
      echo "✅ PR #$pr_number merged successfully."
    else
      echo "❌ Merge failed."
    fi
  else
    echo "ℹ️ Skipping merge."
  fi
}



stgit() {
    case "$1" in
        checkout)
            shift

            if [[ "$1" != "-b" || $# -ne 2 ]]; then
                echo "Usage: stgit branch -b <short-name>"
                return 1
            fi

            local description="$2"
            local branch_type
            local task_id
            local branch_name
            local choice

            # Ensure inside a Git repository
            if ! git rev-parse --is-inside-work-tree &>/dev/null; then
                echo "❌ Not inside a Git repository."
                return 1
            fi

            # Validate description
            if [[ -z "${description//[[:space:]]/}" ]]; then
                echo "❌ Branch description cannot be empty."
                return 1
            fi

            # Select branch type
            echo ""
            echo "Select branch type:"
            echo "  1) feature"
            echo "  2) bugfix"
            echo "  3) hotfix"
            echo ""

            printf "Enter choice [1-3]: "
            read -r choice

            case "$choice" in
                1|feature) branch_type="feature" ;;
                2|bugfix)  branch_type="bugfix" ;;
                3|hotfix)  branch_type="hotfix" ;;
                *)
                    echo "❌ Invalid branch type."
                    return 1
                    ;;
            esac

            # Get TDMS task ID
            echo ""
            printf "Enter TDMS Task ID: "
            read -r task_id

            if [[ -z "${task_id//[[:space:]]/}" ]]; then
                echo "❌ TDMS Task ID is required."
                return 1
            fi

            # Normalize description
            description=$(printf '%s' "$description" |
                tr '[:upper:]' '[:lower:]' |
                sed -E 's/[^a-z0-9]+/-/g; s/^-|-$//g')

            if [[ -z "$description" ]]; then
                echo "❌ Invalid branch description."
                return 1
            fi

            # Generate branch name
            branch_name="${branch_type}/${task_id}-${description}"

            # Validate Git branch name
            if ! git check-ref-format --branch "$branch_name" &>/dev/null; then
                echo "❌ Invalid branch name: $branch_name"
                return 1
            fi

            # Check if branch already exists
            if git show-ref --verify --quiet "refs/heads/$branch_name"; then
                echo "❌ Branch already exists: $branch_name"
                return 1
            fi

            # Confirm creation
            echo ""
            echo "Proposed branch name:"
            echo "  $branch_name"
            echo ""

            printf "Create this branch? [y/N]: "
            read -r confirm

            if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
                echo "❌ Branch creation cancelled."
                return 1
            fi

            # Create and switch branch
            if git switch -c "$branch_name"; then
                echo "✅ Successfully created branch: $branch_name"
            else
                echo "❌ Failed to create branch."
                return 1
            fi
            ;;


        
        commit)
            shift

            if [[ $# -ne 0 ]]; then
                echo "Usage: stgit commit"
                return 1
            fi

            local current_branch
            local branch_suffix
            local task_id
            local commit_type
            local title
            local description
            local commit_message
            local choice
            local confirm

            # Ensure inside a Git repository
            if ! git rev-parse --is-inside-work-tree &>/dev/null; then
                echo "❌ Not inside a Git repository."
                return 1
            fi

            # Get current branch
            current_branch=$(git branch --show-current)

            if [[ -z "$current_branch" ]]; then
                echo "❌ Unable to determine current branch."
                return 1
            fi

            # Extract TDMS task ID from branch name
            # Expected: feature/12345-description
            if [[ "$current_branch" != */* ]]; then
                echo "❌ Invalid branch naming convention."
                return 1
            fi

            branch_suffix="${current_branch#*/}"
            task_id="${branch_suffix%%-*}"

            if [[ ! "$task_id" =~ ^[0-9]+$ ]]; then
                echo "❌ Could not extract a valid TDMS Task ID from branch: $current_branch"
                return 1
            fi

            # Check staged changes
            if git diff --cached --quiet; then
                echo "❌ No staged changes found."
                echo "Stage your changes using: git add <files>"
                return 1
            fi

            # Select commit type
            echo ""
            echo "Select commit type:"
            echo "  1) feat"
            echo "  2) fix"
            echo "  3) refactor"
            echo "  4) test"
            echo "  5) docs"
            echo "  6) chore"
            echo ""

            printf "Enter choice [1-6]: "
            read -r choice

            case "$choice" in
                1|feat)     commit_type="feat" ;;
                2|fix)      commit_type="fix" ;;
                3|refactor) commit_type="refactor" ;;
                4|test)     commit_type="test" ;;
                5|docs)     commit_type="docs" ;;
                6|chore)    commit_type="chore" ;;
                *)
                    echo "❌ Invalid commit type."
                    return 1
                    ;;
            esac

            # Get commit title
            echo ""
            printf "Enter commit title: "
            read -r title

            if [[ -z "${title//[[:space:]]/}" ]]; then
                echo "❌ Commit title is required."
                return 1
            fi

            # Get commit description
            echo ""
            printf "Enter commit description: "
            read -r description

            if [[ -z "${description//[[:space:]]/}" ]]; then
                echo "❌ Commit description is required."
                return 1
            fi

            # Generate commit message
            commit_message="${task_id}:${commit_type}(${title}): ${description}"

            # Show commit message
            echo ""
            echo "Commit message:"
            echo "----------------------------------------"
            echo "$commit_message"
            echo "----------------------------------------"
            echo ""

            # Confirm commit
            printf "Proceed with commit? [y/N]: "
            read -r confirm

            if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
                echo "❌ Commit cancelled."
                return 1
            fi

            # Execute commit
            if git commit -m "$commit_message"; then
                echo "✅ Commit created successfully."
            else
                echo "❌ Failed to create commit."
                return 1
            fi
            ;;

        *)
            echo "Usage: stgit branch -b <description>"
            return 1
            ;;
    esac
}
