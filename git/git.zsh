
pr-create() {
    # Parse command-line arguments
    local use_dynamic_upstream=false

    while [[ "$1" != "" ]]; do
        case "$1" in
            -t)
                use_dynamic_upstream=true
                ;;
            *)
                echo "❌ Unknown option: $1"
                return 1
                ;;
        esac
        shift
    done

    # Check required CLI tools
    for cmd in git gh fzf jq; do
        if ! command -v "$cmd" &>/dev/null; then
            echo "❌ Required command '$cmd' not found. Please install it."
            return 1
        fi
    done

    # Ensure inside a Git repository
    if ! git rev-parse --is-inside-work-tree &>/dev/null; then
        echo "❌ Not inside a Git repository."
        return 1
    fi

    # Get current branch
    local current_branch
    local head_branch

    current_branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
    head_branch="$current_branch"

    if [[ -z "$head_branch" || "$head_branch" == "HEAD" ]]; then
        echo "❌ Unable to determine current branch."
        return 1
    fi

    # Extract TDMS task ID from branch name
    # Expected: feature/12345-description
    if [[ "$head_branch" != */* ]]; then
        echo "❌ Invalid branch naming convention: $head_branch"
        return 1
    fi

    local branch_suffix="${head_branch#*/}"
    local ticket_id="${branch_suffix%%-*}"

    if [[ ! "$ticket_id" =~ ^[0-9]+$ ]]; then
        echo "❌ Could not extract a valid TDMS Task ID from branch: $head_branch"
        return 1
    fi

    echo "Current branch: $head_branch"
    echo "Extracted TDMS Task ID: $ticket_id"

    # Ask for PR title
    local pr_title
    local pr_description
    local confirm

    echo ""
    printf "Enter PR title: "
    read -r pr_title

    if [[ -z "${pr_title//[[:space:]]/}" ]]; then
        echo "❌ PR title is required."
        return 1
    fi

    # Ask for PR short description
    echo ""
    printf "Enter PR short description: "
    read -r pr_description

    if [[ -z "${pr_description//[[:space:]]/}" ]]; then
        echo "❌ PR short description is required."
        return 1
    fi

    # Generate PR title and body
    pr_title="[TDMS-${ticket_id}] ${pr_title}: ${pr_description}"
    local pr_body="tid-${ticket_id}"

    # Show PR details
    echo ""
    echo "----------------------------------------"
    echo "PR Title:"
    echo "$pr_title"
    echo ""
    echo "PR Body:"
    echo "$pr_body"
    echo "----------------------------------------"

    # Extract GitHub repo path from origin remote
    local originPath
    local userName

    originPath=$(git remote get-url origin 2>/dev/null |
        sed -E 's|.*github\.com[:/]([^/]+/[^/.]+)(\.git)?$|\1|')

    if [[ -z "$originPath" || "$originPath" != */* ]]; then
        echo "❌ Could not determine GitHub repository from origin."
        return 1
    fi

    userName="${originPath%%/*}"

    # Determine upstream remote or fall back to origin
    local repo_path
    local upName

    if git remote | grep -q '^upstream$'; then
        repo_path=$(git remote get-url upstream |
            sed -E 's|.*github\.com[:/]([^/]+/[^/.]+)(\.git)?$|\1|')
        upName="upstream"
    else
        repo_path="$originPath"
        upName="origin"
    fi

    if [[ -z "$repo_path" || "$repo_path" != */* ]]; then
        echo "❌ Could not determine repository path."
        return 1
    fi

    # Parse owner and repository
    local owner="${repo_path%%/*}"
    local repo="${repo_path#*/}"
    local upOwner="$owner"

    # Dynamic upstream fork selection
    local selected_upstream

    if $use_dynamic_upstream; then
        echo ""
        echo "Current repo detected: $owner/$repo"
        echo "Fetching list of upstream forks..."

        local forks

        forks=$(gh api "repos/$upOwner/$repo/forks" \
            --paginate --jq '.[].full_name') || {
            echo "❌ Failed to fetch upstream forks."
            return 1
        }

        forks="$upOwner/$repo"$'\n'"$forks"

        selected_upstream=$(echo "$forks" |
            fzf \
                --prompt="Upstream repo > " \
                --header="Type to filter · ↑/↓ move · Enter select · Esc use default ($upOwner/$repo)" \
                --height=60% \
                --reverse \
                --border \
                --info=inline \
                --cycle \
                --select-1 \
                --exit-0)

        if [[ -z "$selected_upstream" ]]; then
            selected_upstream="$upOwner/$repo"
        fi
    else
        selected_upstream="$upOwner/$repo"
    fi

    echo ""
    echo "Selected upstream repo: $selected_upstream"

    # Extract selected owner and repo
    local selected_owner="${selected_upstream%%/*}"
    local selected_repo="${selected_upstream#*/}"

    # Build canonical HTTPS URL
    local https_url="https://github.com/$selected_upstream.git"

    # Helper: normalize GitHub remote URL
    local normalize_url

    normalize_url() {
        local url="$1"

        url="${url#git@github.com:}"
        url="${url#https://github.com/}"
        url="${url#ssh://git@github.com/}"
        url="${url%.git}"

        echo "$url"
    }

    local selected_normalized
    selected_normalized=$(normalize_url "$https_url")

    # Find existing remote
    local found_remote_name=""

    while read -r remote_name remote_url remote_type; do
        [[ -z "$remote_url" ]] && continue

        local remote_normalized
        remote_normalized=$(normalize_url "$remote_url")

        if [[ "$remote_normalized" == "$selected_normalized" ]]; then
            found_remote_name="$remote_name"
            break
        fi
    done < <(git remote -v)

    # Add remote if it doesn't exist
    if [[ -n "$found_remote_name" ]]; then
        echo "Remote for '$selected_upstream' already exists as '$found_remote_name'."
        selected_owner="$found_remote_name"
    else
        if [[ "$selected_owner" != "origin" && "$selected_owner" != "upstream" ]]; then
            echo "Adding new remote '$selected_owner' -> $https_url"

            if ! git remote add "$selected_owner" "$https_url"; then
                echo "❌ Failed to add remote."
                return 1
            fi
        else
            echo "Skipping creation of reserved remote '$selected_owner'."
        fi
    fi

    echo "Using remote: $selected_owner"

    # Fetch branches
    echo ""
    echo "Fetching branches from $selected_upstream..."

    if ! git fetch "$selected_owner"; then
        echo "❌ Failed to fetch branches from $selected_owner."
        return 1
    fi

    # List available remote branches
    local branches

    branches=$(git branch -r |
        sed -E "s/^[[:space:]]*//; s|^${selected_owner}/||" |
        grep -v ' -> ' |
        sort -u)

    if [[ -z "$branches" ]]; then
        echo "❌ No remote branches found."
        return 1
    fi

    # Determine default base branch
    local default_selection

    if echo "$branches" | grep -qx "$current_branch"; then
        default_selection="$current_branch"
    elif [[ "$current_branch" == stg* ]]; then
        default_selection="staging"
    elif [[ "$current_branch" == dev* ]]; then
        default_selection="development"
    else
        default_selection="production"
    fi

    # Use production if it exists, otherwise fall back to first available branch
    if ! echo "$branches" | grep -qx "$default_selection"; then
        if echo "$branches" | grep -qx "production"; then
            default_selection="production"
        else
            default_selection=$(echo "$branches" | head -n 1)
        fi
    fi

    # Select base branch
    local base_branch

    base_branch=$(echo "$branches" |
        fzf \
            --prompt="Base branch > " \
            --header="Default: $default_selection · Type to filter · Enter select · Esc cancel" \
            --height=60% \
            --reverse \
            --border \
            --info=inline \
            --cycle \
            --preview="git log '$selected_owner'/{} --oneline --decorate -n 8" \
            --preview-window="right,60%,border-left" \
            --query="$default_selection")

    if [[ -z "$base_branch" ]]; then
        echo "❌ No branch selected. Aborting."
        return 1
    fi

    # Confirm PR creation
    echo ""
    echo "----------------------------------------"
    echo "Source      : $userName:$head_branch"
    echo "Destination : $selected_upstream:$base_branch"
    echo "PR Title    : $pr_title"
    echo "PR Body     : $pr_body"
    echo "----------------------------------------"

    printf "Create pull request? [y/N]: "
    read -r confirm

    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo "❌ PR creation cancelled."
        return 1
    fi

    # Push current branch to origin
    echo ""
    echo "Pushing to origin/$head_branch..."

    if ! git push -u origin "$head_branch"; then
        echo "❌ Failed to push branch."
        return 1
    fi

    # Create PR
    echo ""
    echo "Creating pull request..."

    gh pr create \
        --base "${selected_upstream%%/*}:$base_branch" \
        --head "$userName:$head_branch" \
        --title "$pr_title" \
        --body "$pr_body" \
        --label "$default_selection" \
        -w

    if [[ $? -eq 0 ]]; then
        echo "✅ Pull request created successfully."
    else
        echo "❌ Failed to create pull request."
        return 1
    fi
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
    fzf --prompt="Open PR > " \
        --header="Type to search title or number · Enter select · Esc cancel" \
        --height=60% \
        --reverse \
        --border \
        --info=inline \
        --cycle \
        --preview-window="right,60%,border-left" \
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



sg() {
    case "$1" in
        checkout)
            shift

            if [[ "$1" != "-b" || $# -ne 2 ]]; then
                echo "Usage: sg branch -b <short-name>"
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
            branch_type=$(printf '%s\n' feature bugfix hotfix | fzf \
                --prompt="Branch type > " \
                --header="Type to filter · ↑/↓ move · Enter select · Esc cancel" \
                --height=40% --reverse --border --info=inline --cycle)
            if [[ -z "$branch_type" ]]; then
                echo "❌ No branch type selected."
                return 1
            fi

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
                echo "Usage: sg commit"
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
            commit_type=$(printf '%s\n' feat fix refactor test docs chore | fzf \
                --prompt="Commit type > " \
                --header="Type to filter · ↑/↓ move · Enter select · Esc cancel" \
                --height=50% --reverse --border --info=inline --cycle)
            if [[ -z "$commit_type" ]]; then
                echo "❌ No commit type selected."
                return 1
            fi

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
            echo "Usage: sg branch -b <description>"
            return 1
            ;;
    esac
}
