#!/usr/bin/env bash
#
# Sets up AI-generated git commit messages and branch names with mittwald AI:
# installs cmai and configures it. For commit messages, it installs a
# prepare-commit-msg hook into the git template directory. For branch names, it
# installs the command `git branch-ai`.
#
# Runs with bash 3.2 or later on Linux, macOS and Windows (Git Bash).
#
# Everything runs from main() at the end of the file, so that a partially
# downloaded script (curl | bash) does nothing.

set -euo pipefail

# cmai is third-party code. The installer downloads the latest version, checks
# the script for unexpected content (see cmai_script_findings) and installs the
# script itself. No downloaded code runs during the installation.
# CMAI_REPO, CMAI_BIN_DIR and CMAI_KEYCHAIN_ENTRY can be set in the
# environment. The tests use them to stay inside a sandbox.
CMAI_REPO="${CMAI_REPO:-https://github.com/mrgoonie/cmai.git}"
CMAI_INSTALL_DIR="${HOME}/git-commit-ai"
# Options that this installer, the hook and the git branch-ai command need.
# Older cmai versions lack them.
CMAI_REQUIRED_OPTIONS=(--message-only --branch-name-only --print-config --use-custom --clear-model-options --max-output-tokens --extra-body)
CMAI_CONFIG_DIR="${HOME}/.config/git-commit-ai"
# On Linux and macOS, the hook lives here once. The template directory and the
# repositories link to it, so that an update of the hook reaches all of them.
# `git init` and `git clone` copy the link from the template directory.
HOOK_SOURCE="${CMAI_INSTALL_DIR}/prepare-commit-msg"
# How deep the installer looks for repositories below a directory of --repos.
REPO_SEARCH_DEPTH=5
# The command `git branch-ai` lives here. The directory of the cmai command
# gets a link to it (on Windows a copy), so that git finds it on the PATH.
BRANCH_COMMAND='git-branch-ai'
BRANCH_COMMAND_SOURCE="${CMAI_INSTALL_DIR}/${BRANCH_COMMAND}"
# The default short git alias for the command: `git bai`.
BRANCH_ALIAS='bai'

# The system keychain keeps the API key if a keychain exists and the installed
# cmai takes the key from the environment variable CMAI_API_KEY. The hook finds
# the name of the keychain entry in KEYCHAIN_FILE. Without a keychain, the key
# stays in the key file of cmai, which only the user can read.
KEYCHAIN_ENTRY="${CMAI_KEYCHAIN_ENTRY:-git-commit-ai}"
KEYCHAIN_ACCOUNT='api-key'
KEYCHAIN_LABEL='mittwald AI API key (git-commit-ai)'
KEYCHAIN_FILE="${CMAI_CONFIG_DIR}/keychain"

# Hosts that the cmai script names today. Another host is a finding.
CMAI_KNOWN_HOSTS=' openrouter.ai localhost 127.0.0.1 github.com my-api.com '
# Constructs that cmai has no need for, as "description|extended regex".
WORD_START='(^|[^[:alnum:]_.-])'
WORD_END='([^[:alnum:]_-]|$)'
CMAI_UNEXPECTED_PATTERNS=(
  "runs generated code (eval)|${WORD_START}eval${WORD_END}"
  "decodes hidden data|${WORD_START}(base64|xxd|uudecode|openssl)${WORD_END}"
  "opens a raw network connection|/dev/(tcp|udp)/"
  "starts a tool that cmai does not need|${WORD_START}(sudo|wget|nc|ncat|netcat|socat|ssh|scp|sftp|telnet|python[0-9.]*|perl|ruby|php|crontab|nohup|setsid|disown|chattr|mkfifo)${WORD_END}"
  "pipes data into a shell|\\|[[:space:]]*(ba|z|da)?sh${WORD_END}"
  "runs a command string in a shell|${WORD_START}(ba|z|da)?sh[[:space:]]+-c${WORD_END}"
  "loads another script|${WORD_START}source[[:space:]]"
  "names a sensitive file|\\.ssh|authorized_keys|\\.gnupg|\\.aws|\\.netrc|\\.git-credentials|_history|\\.bashrc|\\.bash_profile|\\.profile|\\.zshrc|/etc/(passwd|shadow)|/proc/"
  "changes the git configuration|${WORD_START}git[[:space:]]+(config|remote)${WORD_END}|credential"
  "deletes directories|${WORD_START}rm[[:space:]]+-[[:alpha:]]*[rR]"
  "contains encoded text|\\\\x[0-9a-fA-F]{2}|\\\\[0-7]{3}"
  "starts a background process|[^&]&[[:space:]]*\$"
)

AI_BASE_URL='https://llm.aihosting.mittwald.de/v1'
AI_MODEL='Qwen3.8-27B-NVFP4'
AI_MAX_OUTPUT_TOKENS=32768
AI_EXTRA_BODY='{"chat_template_kwargs":{"enable_thinking":false}}'

# Every hook written by this installer contains one of these two texts. The
# git branch-ai command contains the first one.
HOOK_SIGNATURE='Installed by install-git-commit-ai.sh'
HOOK_SIGNATURE_OLD='cmai --message-only'

# The hook and the git branch-ai command are generated from these parts:
#   head:   what is special for the script, and its status texts
#   setup:  runner_setup_content, the limits and the status line
#   run:    runner_run_content, which runs cmai and sets RESULT
#   tail:   what the script does with RESULT
# Each generated script is one file without any other file of the installer.

# The limits, the status line and the keychain access of a generated script.
# The script sets these variables before: WHAT, CMAI_ARGS, FAIL_STATUS and
# MESSAGES.
runner_setup_content() {
  cat <<'RUNNER_EOF'
MAX_ATTEMPTS=3
TIMEOUT_SECONDS=30            # limit of the first attempt
TIMEOUT_INCREASE_PERCENT=50   # growth of the limit after each timeout: 30s, 45s, 68s
KILL_AFTER_SECONDS=2          # time for cmai to stop before it is killed
BUSY_RETRIES=3                # more runs after a rate limit or a busy server
BUSY_WAIT_SECONDS=2           # wait before the first of them, doubled each time: 2s, 4s, 8s
KEYCHAIN_SECONDS=10           # limit for reading the API key from the system keychain

# The installer writes the name of the keychain entry to this file when it
# stores the API key in the system keychain.
KEYCHAIN_FILE="${HOME}/.config/git-commit-ai/keychain"
KEYCHAIN_ACCOUNT='api-key'

FRAMES_PER_SECOND=20
MESSAGE_FRAMES=60   # frames until the next text, about 3 seconds

# On a terminal, the status is one line that is rewritten in place.
if [ -t 2 ] && [ "${TERM:-dumb}" != "dumb" ]; then
  LIVE=1
else
  LIVE=0
fi
if [ "${LIVE}" -eq 1 ] && [ -z "${NO_COLOR:-}" ]; then
  COLOR=1
  C_RED=$'\033[1;38;2;240;98;118m'      # red that fits the colors of mittwald
  C_REMARK=$'\033[3;38;2;231;160;134m'  # mittwald salmon, italic
  C_RESET=$'\033[0m'
else
  COLOR=0
  C_RED=''
  C_REMARK=''
  C_RESET=''
fi

# Colors of the status text (24-bit): mittwald blue, purple, salmon and rose.
# The colors flow through the letters. The part of the text that shows the
# elapsed share of the time limit is bold and in full color, the rest is muted.
GRADIENT_STOPS=(75 56 232  155 110 216  231 160 134  182 117 133)
GRADIENT_SIZE=60    # color steps of one cycle through all stops
MUTED_GRAY=125      # the muted colors are a mix with this gray
MUTED_PERCENT=62
BRIGHT=()
MUTED=()

# Fills BRIGHT and MUTED with one escape sequence per color step.
build_gradient() {
  local stops=$(( ${#GRADIENT_STOPS[@]} / 3 ))
  local step segment from to position ease channel value bright muted
  for ((step = 0; step < GRADIENT_SIZE; step++)); do
    segment=$(( step * stops / GRADIENT_SIZE ))
    from=$(( segment * 3 ))
    to=$(( (from + 3) % ${#GRADIENT_STOPS[@]} ))
    position=$(( step * stops % GRADIENT_SIZE * 1000 / GRADIENT_SIZE ))
    ease=$(( position * position * (3000 - 2 * position) / 1000000 ))
    bright=''
    muted=''
    for channel in 0 1 2; do
      value=$(( GRADIENT_STOPS[from + channel] + (GRADIENT_STOPS[to + channel] - GRADIENT_STOPS[from + channel]) * ease / 1000 ))
      bright+=";${value}"
      muted+=";$(( value + (MUTED_GRAY - value) * MUTED_PERCENT / 100 ))"
    done
    BRIGHT[step]=$'\033'"[0;1;38;2${bright}m"
    MUTED[step]=$'\033'"[0;38;2${muted}m"
  done
}

# Draws the status line. $1 = text, $2 = frame number, $3 = number of text
# characters in full color.
draw() {
  local text="$1"
  local length=${#1}
  local line=''
  local i step
  if [ "${COLOR}" -eq 1 ]; then
    for ((i = 0; i < length; i++)); do
      step=$(( (i * GRADIENT_SIZE / length + GRADIENT_SIZE - $2 * 2 % GRADIENT_SIZE) % GRADIENT_SIZE ))
      if [ "${i}" -lt "$3" ]; then
        line+="${BRIGHT[step]}${text:i:1}"
      else
        line+="${MUTED[step]}${text:i:1}"
      fi
    done
    line+="${C_RESET}"
  else
    line="${text}"
  fi
  printf '\r%s\033[K' "${line}" >&2
}

# Replaces the status line with the status text in full color and the remark
# that says that cmai is done. $1 = index in MESSAGES, $2 = frame number.
finish_done() {
  local text="${MESSAGES[$1]%%|*}..."
  local remark="${MESSAGES[$1]#*|}"
  if [ "${LIVE}" -eq 1 ]; then
    draw "${text}" "$2" "${#text}"
    printf ' %s%s%s\n' "${C_REMARK}" "${remark}" "${C_RESET}" >&2
  else
    printf '%s %s\n' "${text}" "${remark}" >&2
  fi
}

# Replaces the status line with a final line. $1 = color, $2 = text.
finish() {
  if [ "${LIVE}" -eq 1 ]; then
    printf '\r\033[K' >&2
  fi
  printf '%s%s%s\n' "$1" "$2" "${C_RESET}" >&2
}

# Prints the last lines of cmai output. Control characters are removed, so that
# text from the API cannot send escape sequences to the terminal.
cmai_output() {
  local file
  for file in "${ERR_FILE}" "${OUT_FILE}"; do
    [ -s "${file}" ] || continue
    LC_ALL=C tr -d '\000-\010\013-\037\177' < "${file}" |
      grep -v '^[[:space:]]*$' | tail -n 3 | cut -c 1-300 | sed 's/^/  /'
    return
  done
}

# Reports why cmai generated nothing and exits. $1 = reason, $2 = "details" to
# add the cmai output.
fail() {
  finish "${C_RED}" "No ${WHAT} generated: $1"
  if [ "${2:-}" = details ]; then
    cmai_output >&2
    if [ -n "${keychain_error}" ]; then
      printf '  %s\n' "${keychain_error}" >&2
    fi
  fi
  exit "${FAIL_STATUS}"
}

# Prints the PowerShell script that prints a generic credential from the
# Windows Credential Manager. The name of the credential is in the environment
# variable CMAI_KEYCHAIN_TARGET.
windows_credential_script() {
  cat <<'POWERSHELL_EOF'
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CmaiCredential {
  [StructLayout(LayoutKind.Sequential)]
  struct Credential {
    public uint Flags; public uint Type; public IntPtr TargetName; public IntPtr Comment;
    public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
    public uint BlobSize; public IntPtr Blob; public uint Persist; public uint AttributeCount;
    public IntPtr Attributes; public IntPtr TargetAlias; public IntPtr UserName;
  }
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CredReadW(string target, uint type, uint flags, out IntPtr credential);
  [DllImport("advapi32.dll")]
  static extern void CredFree(IntPtr credential);
  public static string Read(string target) {
    IntPtr pointer;
    if (!CredReadW(target, 1, 0, out pointer)) { return null; }
    try {
      Credential credential = (Credential)Marshal.PtrToStructure(pointer, typeof(Credential));
      return Marshal.PtrToStringUni(credential.Blob, (int)credential.BlobSize / 2);
    } finally { CredFree(pointer); }
  }
}
'@
$secret = [CmaiCredential]::Read($env:CMAI_KEYCHAIN_TARGET)
if ($null -eq $secret) { exit 1 }
[Console]::Out.Write($secret)
POWERSHELL_EOF
}

# Prints the API key from the system keychain. $1 = name of the keychain entry.
keychain_get() {
  local script
  case "${OSTYPE:-}" in
    darwin*)
      security find-generic-password -s "$1" -a "${KEYCHAIN_ACCOUNT}" -w
      ;;
    msys*|cygwin*)
      # -EncodedCommand takes the script as base64 of UTF-16, which needs no quoting.
      script="$(windows_credential_script | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\r\n')"
      CMAI_KEYCHAIN_TARGET="$1" MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' \
        powershell.exe -NoProfile -NonInteractive -EncodedCommand "${script}"
      ;;
    *)
      secret-tool lookup service "$1" account "${KEYCHAIN_ACCOUNT}"
      ;;
  esac
}

keychain_error=''
RUNNER_EOF
}

# Runs cmai with CMAI_ARGS, with the time limits and the status line. Sets
# RESULT to the output of cmai, or reports the reason and exits.
runner_run_content() {
  cat <<'RUNNER_EOF'
# git starts hooks and commands with its own PATH, which can lack the
# directory of cmai.
CMAI="$(command -v cmai 2>/dev/null)" || CMAI="${HOME}/git-commit-ai/git-commit.sh"
[ -x "${CMAI}" ] || fail "cmai not found"

WORK_DIR="$(mktemp -d 2>/dev/null)" || fail "mktemp failed"
OUT_FILE="${WORK_DIR}/out"
ERR_FILE="${WORK_DIR}/err"
child=''

tick() {
  sleep 0.05 2>/dev/null || sleep 1
}

# Sends a signal to cmai and to the processes that cmai started. $1 = signal.
signal_cmai() {
  kill "-$1" -- "-${child}" 2>/dev/null || kill "-$1" "${child}" 2>/dev/null
}

# Runs from the EXIT trap.
# shellcheck disable=SC2329
cleanup() {
  [ -n "${child}" ] && signal_cmai TERM
  rm -f "${OUT_FILE}" "${ERR_FILE}"
  rmdir "${WORK_DIR}" 2>/dev/null
}
trap cleanup EXIT
# cmai runs in its own process group, so Ctrl-C does not reach cmai. This
# script exits instead, and cleanup stops cmai.
trap '[ "${LIVE}" -eq 1 ] && printf "%s\n" "${C_RESET}" >&2; exit 130' INT
trap 'exit 143' TERM HUP

if [ "${COLOR}" -eq 1 ]; then
  build_gradient
fi

# The key goes to cmai in the environment and never touches the disk. A cmai
# version that cannot take the key from the environment uses its own key file.
api_key=''
if [ -s "${KEYCHAIN_FILE}" ]; then
  IFS= read -r keychain_entry < "${KEYCHAIN_FILE}"
  IFS= read -r -t "${KEYCHAIN_SECONDS}" api_key < <(keychain_get "${keychain_entry}" 2>/dev/null)
  api_key="${api_key%$'\r'}"
  if [ -z "${api_key}" ]; then
    keychain_error='The API key could not be read from the system keychain. Re-run the installer to store the key again.'
  fi
fi

# True if cmai failed because the API is rate limited (HTTP 429) or busy (HTTP
# 502, 503 or 504). Another run can then succeed.
api_busy() {
  grep -Eq 'HTTP (429|502|503|504)([^0-9]|$)' "${ERR_FILE}" "${OUT_FILE}" 2>/dev/null
}

# Waits before cmai runs again. The status line counts the seconds down.
# $1 = seconds.
wait_busy() {
  local frames=$(($1 * FRAMES_PER_SECOND))
  local frame=0
  local text
  [ "${LIVE}" -eq 1 ] || printf 'API busy, trying again in %ss\n' "$1" >&2
  while [ "${frame}" -lt "${frames}" ]; do
    if [ "${LIVE}" -eq 1 ]; then
      text="API busy, trying again in $(( (frames - frame + FRAMES_PER_SECOND - 1) / FRAMES_PER_SECOND ))s..."
      draw "${text}" "${frame}" "$((frame * ${#text} / frames))"
    fi
    frame=$((frame + 1))
    tick
  done
}

attempts=0
busy_retries=0
busy_wait="${BUSY_WAIT_SECONDS}"
exitcode=0
while [ "${attempts}" -lt "${MAX_ATTEMPTS}" ]; do
  attempts=$((attempts + 1))
  message_start=$((RANDOM % ${#MESSAGES[@]}))
  message_index="${message_start}"
  started="${SECONDS}"
  timed_out=0
  frame=0
  text=''
  # With job control, cmai gets its own process group. This script can then
  # stop cmai together with the curl process that cmai started.
  set -m
  CMAI_API_KEY="${api_key}" "${CMAI}" "${CMAI_ARGS[@]}" > "${OUT_FILE}" 2> "${ERR_FILE}" < /dev/null &
  child=$!
  set +m
  if [ "${LIVE}" -eq 0 ]; then
    printf '%s...\n' "${MESSAGES[message_start]%%|*}" >&2
  fi

  while kill -0 "${child}" 2>/dev/null; do
    elapsed=$((SECONDS - started))
    if [ "${elapsed}" -ge "${TIMEOUT_SECONDS}" ]; then
      timed_out=1
      signal_cmai TERM
      grace=$((KILL_AFTER_SECONDS * FRAMES_PER_SECOND))
      while [ "${grace}" -gt 0 ] && kill -0 "${child}" 2>/dev/null; do
        tick
        grace=$((grace - 1))
      done
      signal_cmai KILL
      break
    fi
    if [ "${LIVE}" -eq 1 ]; then
      if [ $((frame % MESSAGE_FRAMES)) -eq 0 ]; then
        # Every MESSAGE_FRAMES frames the next text; the integer division is intended.
        # shellcheck disable=SC2017
        message_index=$(( (message_start + frame / MESSAGE_FRAMES * 7) % ${#MESSAGES[@]} ))
        text="${MESSAGES[message_index]%%|*}..."
      fi
      draw "${text}" "${frame}" "$((elapsed * ${#text} / TIMEOUT_SECONDS))"
    fi
    frame=$((frame + 1))
    tick
  done
  wait "${child}" 2>/dev/null; exitcode=$?
  child=''

  if [ "${timed_out}" -eq 0 ]; then
    # A rate limit or a busy server does not use up an attempt.
    if [ "${exitcode}" -ne 0 ] && [ "${busy_retries}" -lt "${BUSY_RETRIES}" ] && api_busy; then
      busy_retries=$((busy_retries + 1))
      attempts=$((attempts - 1))
      wait_busy "${busy_wait}"
      busy_wait=$((busy_wait * 2))
      continue
    fi
    break
  fi
  if [ "${attempts}" -ge "${MAX_ATTEMPTS}" ]; then
    fail "cmai timed out after ${TIMEOUT_SECONDS}s (attempt ${attempts}/${MAX_ATTEMPTS})" details
  fi
  [ "${LIVE}" -eq 1 ] || printf 'Timed out after %ss\n' "${TIMEOUT_SECONDS}" >&2
  TIMEOUT_SECONDS=$((TIMEOUT_SECONDS + (TIMEOUT_SECONDS * TIMEOUT_INCREASE_PERCENT + 99) / 100))
done

if [ "${exitcode}" -ne 0 ]; then
  if [ "${busy_retries}" -gt 0 ] && api_busy; then
    fail "cmai failed (exit ${exitcode}), API still busy (retry ${busy_retries}/${BUSY_RETRIES})" details
  fi
  fail "cmai failed (exit ${exitcode})" details
fi
# jq for Windows ends lines with a carriage return.
RESULT="$(tr -d '\r' < "${OUT_FILE}")"
[ -n "${RESULT}" ] || fail "cmai returned an empty ${WHAT}" details
RUNNER_EOF
}

# The prepare-commit-msg hook. On Linux and macOS the installer writes it to
# HOOK_SOURCE; on Windows it writes a copy into each hooks directory.
hook_content() {
  cat <<'HOOK_EOF'
#!/usr/bin/env bash
#
# prepare-commit-msg hook: puts a commit message generated by cmai at the top
# of the message that git opens in the editor.
# Installed by install-git-commit-ai.sh (https://github.com/mittwald/ai-developer-tools).
#
# The hook never blocks a commit. If the generation fails, the hook reports the
# reason and git opens the editor without a generated message.
#
# Runs with bash 3.2 or later on Linux, macOS and Windows (Git for Windows).

MSG_FILE="${1:-}"
SOURCE="${2:-}"   # empty for a plain `git commit`; else message, template, merge, squash or commit

case "${SOURCE}" in
  message|merge|squash|template|commit) exit 0 ;;
esac
[ -n "${MSG_FILE}" ] || exit 0

WHAT='commit message'       # what cmai generates, for the reports
CMAI_ARGS=(--message-only)
FAIL_STATUS=0               # the hook never blocks a commit

# Status texts with a remark, as "text|remark". While cmai runs, the line
# shows "<text>...". When cmai is done, it becomes "<text>... <remark>".
# ASCII only, no line longer than 72 (text and remark together).
MESSAGES=(
  'Asking the diff what it did this time|It confessed.'
  'Translating your changes into human|Fluent now.'
  'Teaching the model to say "fix" politely|Manners acquired.'
  'Squinting at your staged changes|Eyes adjusted.'
  'Pretending this was the plan all along|Nobody suspects a thing.'
  'Turning chaos into Conventional Commits|Order restored!'
  'Finding a nicer word for "oops"|Found one.'
  'Counting the files you swear you never touched|Your secret is safe.'
  'Blaming the previous commit|Case closed.'
  'Resisting the urge to write "misc changes"|Resisted!'
  'Consulting the commit message oracle|The oracle has spoken.'
  'Reading your diff so the reviewers can skim it|Skimmable now.'
  'Making "wip" sound professional|Very professional.'
  'Flipping a coin between feat and fix|It landed.'
  'Brewing a fresh subject line|Served hot!'
  'Squeezing three hours into seventy characters|Squeezed.'
  'Looking for the why behind the what|Found the why.'
  'Polishing the imperative mood|Shiny!'
  'Negotiating with the linter in advance|Deal signed.'
  'Hiding the evidence of trial and error|No evidence left.'
  'Asking the GPUs for their honest opinion|They approve.'
  'Convincing the model that the tabs were intended|Convinced.'
  'Composing a haiku, then deleting it|It was beautiful.'
  'Removing "finally works" from the draft|And it finally works.'
  'Inventing a scope that sounds official|Very official.'
  'Giving your typo fix the gravitas it deserves|Gravitas applied.'
  'Checking whether this counts as a refactor|The verdict is in.'
  'Skipping the part where it says "stuff"|Stuff skipped.'
  'Writing history, one line at a time|History written.'
  'Explaining it to your future self|Future you says thanks!'
  'Dressing up the diff for code review|Looking sharp!'
  'Rounding "quick fix" up to "improvement"|Rounded up.'
  'Decoding what "temp2_final" was supposed to mean|Decoded, mostly.'
  'Warming up the tokens|Nice and toasty.'
  'Deciding this is definitely not a breaking change|Probably.'
  'Searching for a verb that is not "update"|Verb found!'
  'Reticulating commit splines|Splines reticulated.'
  'Fitting an epic into the subject line|It fits!'
  'Taking credit for what the compiler made you do|Credit taken.'
  'Preparing your alibi for git blame|Alibi airtight.'
  'Asking mittwald AI very nicely|It said yes!'
  'Thinking in German, answering in English|Fertig. Done.'
  'Making the changelog proud|The changelog is beaming.'
  'Distilling your diff into one honest sentence|Mostly honest.'
  'Arguing with itself about the scope|It won.'
  'Promising the reviewers it is a small change|Pinky promise.'
  'Steering clear of "various improvements"|Steered clear.'
  'Reading between the hunks|Read it all.'
  'Editing the swear words out of the summary|Squeaky clean.'
  'Trusting that the tests passed|Fingers crossed!'
  'Sorting your hunks by level of embarrassment|Sorted.'
  'Asking the reviewers to look away|They looked away.'
  'Converting caffeine into a commit message|Conversion complete.'
  'Checking whether "refactor" is technically true|Technically true.'
  'Replacing "did stuff" with actual words|Words found.'
  'Measuring the blast radius of this diff|Contained.'
  'Pretending the merge conflict never happened|What conflict?'
  'Folding forty lines of changes into one|Neatly folded.'
  'Interviewing the lines you deleted|They will be missed.'
  'Giving your variable renames a backstory|Very moving.'
  'Choosing between "add" and "introduce"|Tough call.'
  'Looking for the bug you fixed by accident|Found that one too.'
  'Writing the message your reviewers dream of|Dream delivered.'
  'Weighing the commit against the ticket|Close enough.'
  'Smoothing over the third attempt at this|First try, officially.'
  'Calculating how "minor" this change is|Minor-ish.'
  'Politely ignoring the whitespace changes|Ignored.'
  'Turning your diff into a short story|The end.'
  'Rehearsing the commit for the stand-up|Ready to present.'
  'Asking the hunks to form a single line|They lined up.'
  'Reading the diff twice, just to be sure|Sure now.'
  'Choosing the right amount of enthusiasm|Measured.'
  'Untangling what changed from what moved|Untangled.'
  'Leaving out the part about Friday afternoon|Our secret.'
  'Keeping the subject under 72 characters|With room to spare.'
  'Checking the diff for hidden feelings|None found.'
  'Compressing your intentions into plain English|Compressed.'
  'Paraphrasing the stack trace you fixed|Paraphrased.'
  'Giving the bug a proper send-off|Rest in peace, bug.'
  'Making sure "chore" is not an understatement|It is fine.'
  'Spinning up a few billion parameters|All spinning.'
  'Summarizing the meeting that led to this|Short meeting.'
  'Agreeing on a tense with the model|Imperative it is.'
  'Asking the cloud for a quick favor|Favor granted.'
  'Picking words your future self will understand|Future-proof.'
  'Separating the signal from the semicolons|Signal found.'
  'Writing a message that git log will remember|Memorable.'
  'Trimming the adjectives from your diff|Trimmed.'
  'Avoiding the word "obviously"|Obviously.'
  'Asking the model to be brief, for once|Brief enough.'
  'Describing your fix without blaming anyone|Diplomatic.'
  'Quietly forgetting the debug prints|Gone. Hopefully.'
  'Making the reviewers believe it was easy|Looks easy.'
  'Tuning the subject line to the right pitch|In tune.'
  'Checking the diff against common sense|It passed.'
  'Bribing the tokenizer with spare bytes|Bribe accepted.'
  'Finding the story hidden in your staged files|Once upon a commit.'
  'Considering the word "tweak" very carefully|Rejected.'
  'Asking the model to skip the small talk|Straight to it.'
  'Packing your changes for the trip to main|Packed and ready.'
)

HOOK_EOF
  runner_setup_content
  echo
  runner_run_content
  cat <<'HOOK_EOF'

if { printf '%s\n' "${RESULT}"; cat "${MSG_FILE}"; } > "${MSG_FILE}.tmp" &&
  mv "${MSG_FILE}.tmp" "${MSG_FILE}"; then
  finish_done "${message_index}" "${frame}"
else
  rm -f "${MSG_FILE}.tmp"
  fail "could not write ${MSG_FILE}"
fi
exit 0
HOOK_EOF
}

# The command `git branch-ai`. The installer writes it to BRANCH_COMMAND_SOURCE.
branch_command_content() {
  cat <<'BRANCH_EOF'
#!/usr/bin/env bash
#
# git branch-ai: creates a branch with a name that cmai generates from the
# staged changes, and switches to the branch.
# Installed by install-git-commit-ai.sh (https://github.com/mittwald/ai-developer-tools).
#
# Runs with bash 3.2 or later on Linux, macOS and Windows (Git for Windows).

usage() {
  cat <<'USAGE_EOF'
Usage: git branch-ai [-u | -d <diff>] [-p] [-y]

Creates a branch for your staged changes and switches to it. mittwald AI
generates the name of the branch from the changes. Your changes stay as
they are.

  -u, --unstaged     Use the unstaged and untracked changes, not the staged ones
  -d, --diff <diff>  Use the changes of `git diff <diff>`, for example
                     main...HEAD
  -p, --print        Print the name and do not create the branch
  -y, --yes          Do not ask for the name before the branch is created
  -h                 Show this help
USAGE_EOF
}

unstaged=0
diff_spec=''
PRINT_ONLY=0
ASSUME_YES=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -u|--unstaged) unstaged=1 ;;
    -d|--diff)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo 'git branch-ai: --diff needs a diff, for example main...HEAD' >&2
        exit 1
      fi
      diff_spec="$2"
      shift
      ;;
    -p|--print) PRINT_ONLY=1 ;;
    -y|--yes) ASSUME_YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "git branch-ai: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done
if [ "${unstaged}" -eq 1 ] && [ -n "${diff_spec}" ]; then
  echo 'git branch-ai: use --unstaged or --diff, not both' >&2
  exit 1
fi

WHAT='branch name'          # what cmai generates, for the reports
CMAI_ARGS=(--branch-name-only)
if [ "${unstaged}" -eq 1 ]; then
  CMAI_ARGS+=(--unstaged)
elif [ -n "${diff_spec}" ]; then
  CMAI_ARGS+=(--diff "${diff_spec}")
fi
FAIL_STATUS=1

# Status texts with a remark, as "text|remark". While cmai runs, the line
# shows "<text>...". When cmai is done, it becomes "<text>... <remark>".
# ASCII only, no line longer than 72 (text and remark together).
MESSAGES=(
  'Naming things, the hard part|Named.'
  'Asking the diff what it wants to be called|It chose.'
  'Looking for a name shorter than the diff|Short enough.'
  'Flipping a coin between feat/ and fix/|It landed.'
  'Replacing every space with a hyphen|Hyphenated.'
  'Steering clear of the name "test2"|Steered clear.'
  'Picking a name you can still type on Friday|Typeable.'
  'Growing a new branch|It sprouted.'
  'Ruling out "final-final-v2"|Ruled out.'
  'Reading your staged changes for a title|Titled.'
  'Turning a diff into a few lowercase words|Lowercased.'
  'Keeping the name under fifty characters|With room to spare.'
  'Skipping "my-branch" as a suggestion|Skipped.'
  'Asking mittwald AI for a good name|It had one.'
  'Finding a name the reviewers can pronounce|Pronounceable.'
  'Giving your changes a place to live|Moved in.'
  'Counting the hyphens|All accounted for.'
  'Looking up a better word for "stuff"|Found a real word.'
  'Choosing a prefix with confidence|Confident.'
  'Summarizing your work in three words|Three words it is.'
  'Leaving "wip" out of the name|Left out.'
  'Sharpening the pruning shears|Sharp.'
  'Branching out|Branched.'
  'Finding a name that will age well|Timeless.'
  'Making the branch list one line longer|One more.'
  'Resisting the name "new-new-feature"|Resisted!'
  'Squeezing the idea into a slug|Squeezed.'
  'Asking the hunks what they have in common|They agreed.'
  'Preparing a name for the merge request|Ready to merge. Almost.'
  'Checking that a good name is still free|One was left.'
  'Planting a branch next to main|Planted.'
  'Thinking of a name main will not be jealous of|Diplomatic.'
  'Avoiding a name with your initials and a date|Avoided.'
  'Translating the diff into kebab-case|Kebab served.'
  'Deciding what this branch is really about|Decided.'
  'Trimming the name until it fits a tab title|It fits!'
  'Picking a name that tab completion will like|Completes nicely.'
  'Giving the ticket number a rest|Rested.'
  'Finding the one word your changes share|Found it.'
  'Labeling the box before you fill it|Labeled.'
  'Considering "refactor" one more time|Considered.'
  'Writing the name on a small sign|Sign is up.'
  'Looking for a fork in the road|Took it.'
  'Leaving main in peace|Main says thanks.'
  'Choosing between short and descriptive|Both, somehow.'
  'Reading the diff like a table of contents|Chapter found.'
  'Dropping the word "branch" from the branch name|Dropped.'
  'Naming the branch before the standup asks|Just in time.'
  'Measuring twice, branching once|Measured.'
  'Sending your changes off on their own path|Off they go.'
)
BRANCH_EOF
  echo
  runner_setup_content
  cat <<'BRANCH_EOF'

git rev-parse --git-dir >/dev/null 2>&1 || fail 'this is not a git repository'
if [ "${unstaged}" -eq 0 ] && [ -z "${diff_spec}" ] && git diff --cached --quiet; then
  fail 'there are no staged changes. Stage your changes with "git add", or use --unstaged'
fi

BRANCH_EOF
  runner_run_content
  declare -f terminal_color_depth color prompt_colors
  cat <<'BRANCH_EOF'

# The first line with text. A model can put quotes around the name.
NAME="$(printf '%s\n' "${RESULT}" | LC_ALL=C tr -d "\`\"'" |
  sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' | head -n 1)"
if ! git check-ref-format --branch "${NAME}" >/dev/null 2>&1; then
  fail "cmai returned no valid branch name" details
fi
finish_done "${message_index}" "${frame}"

if [ "${PRINT_ONLY}" -eq 1 ]; then
  printf '%s\n' "${NAME}"
  exit 0
fi

# On a terminal, the name can be changed before the branch is created.
ask_name=0
if [ "${ASSUME_YES}" -eq 0 ] && [ -t 0 ] && [ -t 2 ]; then
  ask_name=1
  prompt='Branch name: '
  if [ "${COLOR}" -eq 1 ]; then
    marker='>'
    prompt_marker=''
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
      *UTF-8*|*utf-8*|*UTF8*|*utf8*)
        marker='›'
        prompt_marker='◆ '
        ;;
    esac
    terminal_color_depth
    prompt_colors
    prompt_bold=$'\033[1m'
    prompt_arrow="${C_BLUE}${prompt_bold}"
    # Readline needs the invisible color sequences marked to track the cursor.
    prompt=$'\001'"${C_CODE}"$'\002'"${prompt_marker}"$'\001'"${C_RESET}${prompt_bold}"$'\002Branch name\001'"${C_RESET}"$'\002 \001'"${prompt_arrow}"$'\002'"${marker}"$'\001'"${C_RESET}"$'\002 '
  fi
fi
while true; do
  if [ "${ask_name}" -eq 1 ]; then
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
      IFS= read -r -e -i "${NAME}" -p "${prompt}" input || { printf '\nNo branch created.\n' >&2; exit 1; }
    else
      # bash 3.2 (macOS) cannot put the name into the input line.
      if [ "${COLOR}" -eq 1 ]; then
        printf '%s%s%s%sBranch name%s [%s] %s%s%s ' \
          "${C_CODE}" "${prompt_marker}" "${C_RESET}" "${prompt_bold}" "${C_RESET}" \
          "${NAME}" "${prompt_arrow}" "${marker}" "${C_RESET}" >&2
      else
        printf 'Branch name [%s]: ' "${NAME}" >&2
      fi
      IFS= read -r input || { printf '\nNo branch created.\n' >&2; exit 1; }
    fi
    # Without the spaces around the input. An empty input keeps the name.
    input="${input#"${input%%[![:space:]]*}"}"
    input="${input%"${input##*[![:space:]]}"}"
    [ -z "${input}" ] || NAME="${input}"
  fi
  if ! git check-ref-format --branch "${NAME}" >/dev/null 2>&1; then
    problem="\"${NAME}\" is not a valid branch name"
  elif git show-ref --verify --quiet "refs/heads/${NAME}"; then
    problem="the branch \"${NAME}\" already exists"
  else
    break
  fi
  if [ "${ask_name}" -eq 0 ]; then
    finish "${C_RED}" "No branch created: ${problem}"
    exit 1
  fi
  printf '%sNo branch created: %s%s\n' "${C_RED}" "${problem}" "${C_RESET}" >&2
done

git checkout -b "${NAME}"
BRANCH_EOF
}
VIM_SNIPPET='" abort git commit when quitting with :q or :q!
augroup GitCommitAbort
  autocmd!
  autocmd FileType gitcommit cnoreabbrev <buffer> q! cq
  autocmd FileType gitcommit cnoreabbrev <buffer> q  cq
augroup END'

# Vim loads defaults.vim (syntax, filetype detection) only while no vimrc
# exists. A new vimrc keeps the defaults with these lines.
# shellcheck disable=SC2016
VIM_DEFAULTS_SNIPPET='" keep the Vim defaults, which Vim skips as soon as a vimrc exists
if filereadable(expand("$VIMRUNTIME/defaults.vim"))
  unlet! skip_defaults_vim
  source $VIMRUNTIME/defaults.vim
endif'

PLATFORM=''            # linux, macos or windows
non_interactive=0
feature_commit=1       # 1 to set up AI commit messages
feature_branch=1       # 1 to set up AI branch names
features_given=0       # 1 if --features names the features
step_number=0          # the number of the last heading
step_total=0           # the number of steps for the chosen features
tmp_dir=''
cmai_path=''           # the cmai script in use
downloaded_script=''
cmai_is_latest=0       # 1 if the installed cmai is the same as the latest one
cmai_api_key=''        # the key that the user gave in step 2
keychain_api_key=''    # the key, if the system keychain keeps it
template_dir=''
hook_path=''
repo_dirs=()           # the directories of --repos

terminal_color_depth() {
  case "${COLORTERM:-}:${TERM_PROGRAM:-}:${WT_SESSION:+wt}" in
    *truecolor*|*24bit*|*iTerm.app*|*WezTerm*|*ghostty*|*vscode*|*mintty*|*wt) COLOR_DEPTH=24 ;;
    *)
      case "${TERM:-}" in
        *256color*|xterm-kitty|alacritty|foot*) COLOR_DEPTH=8 ;;
        *) COLOR_DEPTH=4 ;;
      esac
      ;;
  esac
}

prompt_colors() {
  C_BLUE="$(color 124 112 255 105 34)"  # mittwald blue, lighter for dark terminals
  C_CODE="$(color 231 160 134 216 95)"  # mittwald salmon
}

# The colors of mittwald: blue, purple, salmon and rose. A terminal with 24-bit
# color gets them exactly, a terminal with 256 colors gets the nearest ones.
# Output to a file or a pipe stays plain text without symbols.
setup_colors() {
  FANCY=0
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    terminal_color_depth
    prompt_colors
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
      *UTF-8*|*utf-8*|*UTF8*|*utf8*) FANCY=1 ;;
    esac
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_ITALIC=$'\033[3m'
    C_CYAN="$(color 155 110 216 140 35)"     # mittwald purple
    C_ROSE="$(color 182 117 133 132 35)"     # mittwald rose
    C_DIM="$(color 140 138 160 245 90)"
    C_GREEN="$(color 94 204 150 78 32)"
    C_YELLOW="$(color 240 190 100 221 33)"
    C_RED="$(color 240 98 118 204 31)"
    C_COLOR_NAME="$(color 196 178 240 183 35)"   # light purple
    C_COLOR_VALUE="$(color 240 214 200 223 37)"  # light salmon
    C_BADGE="$(color 255 255 255 231 97)$(background 75 56 232 56 44)${C_BOLD}"
  else
    COLOR_DEPTH=0
    C_RESET=''
    C_BOLD=''
    C_ITALIC=''
    C_DIM=''
    C_RED=''
    C_GREEN=''
    C_YELLOW=''
    C_BLUE=''
    C_CYAN=''
    C_CODE=''
    C_ROSE=''
    C_COLOR_NAME=''
    C_COLOR_VALUE=''
    C_BADGE=''
  fi
  # The progress of slow work goes straight to the terminal, so that it also
  # shows while the output of a command is captured or piped.
  PROGRESS_TTY=''
  if [ "${FANCY}" -eq 1 ] && [ -t 2 ] && { : > /dev/tty; } 2>/dev/null; then
    PROGRESS_TTY=/dev/tty
  fi
  if [ "${FANCY}" -eq 1 ]; then
    BAR='▎'
    M_OK='✔ '
    M_NOTE='▲ '
    M_ERROR='✖ '
    M_ASK='◆ '
  else
    BAR='>'
    M_OK=''
    M_NOTE=''
    M_ERROR=''
    M_ASK=''
  fi
}

# Prints the escape sequence of a text color. $1 $2 $3 = 24-bit color,
# $4 = nearest of 256 colors, $5 = basic color.
color() {
  case "${COLOR_DEPTH}" in
    24) printf '\033[38;2;%s;%s;%sm' "$1" "$2" "$3" ;;
    8) printf '\033[38;5;%sm' "$4" ;;
    *) printf '\033[%sm' "$5" ;;
  esac
}

# Like color, for the background.
background() {
  case "${COLOR_DEPTH}" in
    24) printf '\033[48;2;%s;%s;%sm' "$1" "$2" "$3" ;;
    8) printf '\033[48;5;%sm' "$4" ;;
    *) printf '\033[%sm' "$5" ;;
  esac
}

# Keeps the style $2 for all of $1, also after a part of $1 that ends with
# C_RESET, such as the output of code.
styled() {
  if [ -n "${C_RESET}" ]; then
    printf '%s%s%s' "$2" "${1//"${C_RESET}"/${C_RESET}$2}" "${C_RESET}"
  else
    printf '%s' "$1"
  fi
}

# Prints $1 in bold with the colors of mittwald flowing through the letters.
gradient_text() {
  local text="$1"
  local stops=(75 56 232  155 110 216  231 160 134  182 117 133)
  local length=${#1}
  local i segment from position ease channel value rgb line=''
  if [ "${COLOR_DEPTH}" -ne 24 ]; then
    styled "${text}" "${C_BOLD}${C_BLUE}"
    return
  fi
  for ((i = 0; i < length; i++)); do
    # Position in the gradient from the first to the last stop, 0 to 3000.
    position=$(( i * 3000 / (length > 1 ? length - 1 : 1) ))
    segment=$(( position / 1000 ))
    [ "${segment}" -lt 3 ] || segment=2
    from=$(( segment * 3 ))
    ease=$(( position - segment * 1000 ))
    rgb=''
    for channel in 0 1 2; do
      value=$(( stops[from + channel] + (stops[from + 3 + channel] - stops[from + channel]) * ease / 1000 ))
      # Lighter, so that the dark blue stays readable on a dark terminal.
      value=$(( value + (255 - value) * 25 / 100 ))
      rgb+=";${value}"
    done
    line+=$'\033'"[1;38;2${rgb}m${text:i:1}"
  done
  printf '%s%s' "${line}" "${C_RESET}"
}

# Prints the title of the installer.
banner() {
  if [ "${FANCY}" -eq 1 ]; then
    echo
    echo "  ${C_BLUE}${BAR}${C_RESET} $(gradient_text 'mittwald AI — git commit messages and branch names')"
    echo "  ${C_CYAN}${BAR}${C_RESET} ${C_DIM}Installer is running on $(platform_title).${C_RESET}"
    echo "  ${C_ROSE}${BAR}${C_RESET} ${C_DIM}All changes will be shown before they are applied.${C_RESET}"
  else
    echo "${C_GREEN}Installer is running on $(platform_title).${C_RESET}"
    echo "${C_DIM}All changes will be shown before they are applied.${C_RESET}"
  fi
}

# Prints the end of the installation.
outro() {
  if [ "${FANCY}" -eq 1 ]; then
    echo "  ${C_GREEN}${M_OK}${C_RESET}$(gradient_text 'All set. Happy committing!')"
    echo
  fi
}

# Progress of slow work, in the style of the status line of the hook: the
# colors of mittwald flow through the text, and the bold part grows with the
# elapsed share of PROGRESS_SECONDS.
PROGRESS_SECONDS=20         # the time limit of `limited`
PROGRESS_DELAY_FRAMES=6     # work that ends within 0.3 seconds shows nothing
PROGRESS_STOPS=(75 56 232  155 110 216  231 160 134  182 117 133)
PROGRESS_STEPS=60           # color steps of one cycle through all stops
PROGRESS_BRIGHT=()
PROGRESS_MUTED=()
PROGRESS_PID=''

# Fills PROGRESS_BRIGHT and PROGRESS_MUTED with one escape sequence per color
# step. The muted colors are a mix with gray.
build_progress_gradient() {
  local stop_count=$(( ${#PROGRESS_STOPS[@]} / 3 ))
  local step segment from to position ease channel value bright muted
  for ((step = 0; step < PROGRESS_STEPS; step++)); do
    segment=$(( step * stop_count / PROGRESS_STEPS ))
    from=$(( segment * 3 ))
    to=$(( (from + 3) % ${#PROGRESS_STOPS[@]} ))
    position=$(( step * stop_count % PROGRESS_STEPS * 1000 / PROGRESS_STEPS ))
    ease=$(( position * position * (3000 - 2 * position) / 1000000 ))
    bright=''
    muted=''
    for channel in 0 1 2; do
      value=$(( PROGRESS_STOPS[from + channel] + (PROGRESS_STOPS[to + channel] - PROGRESS_STOPS[from + channel]) * ease / 1000 ))
      bright+=";$(( value + (255 - value) * 25 / 100 ))"
      muted+=";$(( value + (125 - value) * 62 / 100 ))"
    done
    PROGRESS_BRIGHT[step]=$'\033'"[0;1;38;2${bright}m"
    PROGRESS_MUTED[step]=$'\033'"[0;38;2${muted}m"
  done
}

# Prints $1 with the colors flowing. $2 = frame number, $3 = number of
# characters in bold and full color.
progress_text() {
  local text="$1"
  local length=${#1}
  local line='' i step
  if [ "${COLOR_DEPTH}" -ne 24 ]; then
    printf '%s%s%s%s%s' "${C_BOLD}${C_BLUE}" "${text:0:$3}" "${C_RESET}${C_DIM}" "${text:$3}" "${C_RESET}"
    return
  fi
  [ "${#PROGRESS_BRIGHT[@]}" -gt 0 ] || build_progress_gradient
  for ((i = 0; i < length; i++)); do
    step=$(( (i * PROGRESS_STEPS / length + PROGRESS_STEPS - $2 * 2 % PROGRESS_STEPS) % PROGRESS_STEPS ))
    if [ "${i}" -lt "$3" ]; then
      line+="${PROGRESS_BRIGHT[step]}${text:i:1}"
    else
      line+="${PROGRESS_MUTED[step]}${text:i:1}"
    fi
  done
  printf '%s%s' "${line}" "${C_RESET}"
}

# Runs a command and shows what it does while it runs. The output and the exit
# status of the command stay as they are.
# $1 = "quote" to show the progress inside the quote bar of the last action,
#      or "line" for a line of its own
# $2 = what the command does, such as "Downloading cmai"
# $3 = remark when the command succeeds, $4 = remark when it fails. The remark
#      "failed" is an error in red; any other remark is a plain answer, such as
#      "not available", in gray.
# The rest is the command.
# Stops the command of with_progress and its processes after Ctrl-C.
# Runs from the INT trap of with_progress.
# shellcheck disable=SC2329
progress_interrupted() {
  kill -TERM -- "-${PROGRESS_PID}" 2>/dev/null || kill -TERM "${PROGRESS_PID}" 2>/dev/null || true
  wait "${PROGRESS_PID}" 2>/dev/null || true
  printf '\r\033[K\033[?25h' >&9
  exit 130
}

with_progress() {
  local place="$1" text="$2..." remark_ok="$3" remark_failed="$4"
  local prefix='  ' frame=0 shown=0 status=0 started="${SECONDS}" elapsed bright
  shift 4
  if [ -z "${PROGRESS_TTY}" ]; then
    "$@"
    return
  fi
  [ "${place}" = quote ] && prefix="  ${C_CYAN}${BAR}${C_RESET} "

  # With job control, the command runs in its own process group, so that
  # Ctrl-C can stop it together with the processes that it started. A process
  # group in the background must not read from the terminal, so a terminal on
  # stdin is replaced with /dev/null.
  set -m
  if [ -t 0 ]; then
    "$@" < /dev/null &
  else
    "$@" <&0 &
  fi
  PROGRESS_PID=$!
  set +m
  exec 9> "${PROGRESS_TTY}"
  trap 'progress_interrupted' INT
  while kill -0 "${PROGRESS_PID}" 2>/dev/null; do
    if [ "${frame}" -ge "${PROGRESS_DELAY_FRAMES}" ]; then
      [ "${shown}" -eq 1 ] || printf '\033[?25l' >&9
      shown=1
      elapsed=$((SECONDS - started))
      bright=$(( elapsed >= PROGRESS_SECONDS ? ${#text} : elapsed * ${#text} / PROGRESS_SECONDS ))
      printf '\r%s%s' "${prefix}" "$(progress_text "${text}" "${frame}" "${bright}")" >&9
      printf '\033[K' >&9
    fi
    frame=$((frame + 1))
    sleep 0.05 2>/dev/null || sleep 1
  done
  wait "${PROGRESS_PID}" || status=$?
  trap - INT
  PROGRESS_PID=''

  if [ "${shown}" -eq 1 ]; then
    elapsed=$((SECONDS - started))
    printf '\r%s' "${prefix}" >&9
    if [ "${status}" -eq 0 ]; then
      printf '%s%s%s' "${C_GREEN}" "${M_OK}" "${C_RESET}" >&9
    elif [ "${status}" -eq 124 ] || [ "${remark_failed}" = failed ]; then
      printf '%s%s%s' "${C_RED}" "${M_ERROR}" "${C_RESET}" >&9
    else
      printf '%s○ %s' "${C_DIM}" "${C_RESET}" >&9
    fi
    printf '%s ' "$(progress_text "${text}" "${frame}" "${#text}")" >&9
    if [ "${status}" -eq 0 ]; then
      printf '%s%s%s' "${C_ITALIC}${C_CODE}" "${remark_ok}" "${C_RESET}" >&9
    elif [ "${status}" -eq 124 ]; then
      printf '%stimed out%s' "${C_ITALIC}${C_RED}" "${C_RESET}" >&9
    elif [ "${remark_failed}" = failed ]; then
      printf '%s%s%s' "${C_ITALIC}${C_RED}" "${remark_failed}" "${C_RESET}" >&9
    else
      printf '%s%s%s' "${C_ITALIC}${C_DIM}" "${remark_failed}" "${C_RESET}" >&9
    fi
    [ "${elapsed}" -lt 1 ] || printf '  %s%ss%s' "${C_DIM}" "${elapsed}" "${C_RESET}" >&9
    printf '\033[K\n\033[?25h' >&9
  fi
  exec 9>&-
  return "${status}"
}

usage() {
  echo "Usage: install-git-commit-ai.sh [--non-interactive] [--features LIST] [--repos DIR]..."
  echo
  echo "  --non-interactive  Do not prompt; accept the default answer of every step."
  echo "                     The default keeps an existing hook, command or alias from"
  echo "                     another source and does not install a cmai script with"
  echo "                     unexpected content."
  echo "  --features LIST    Set up the features of LIST and do not ask for them:"
  echo "                     commit (commit messages), branch (branch names) or"
  echo "                     commit,branch (the default)."
  echo "  --repos DIR        Look for repositories in DIR (can repeat). A repository"
  echo "                     with a copy of the hook from this installer gets a link to"
  echo "                     the hook instead (on Windows: the current hook). The"
  echo "                     repository in the current directory is always checked."
  echo "  -h, --help         Show this help"
  echo
  echo "Environment:"
  echo "  MITTWALD_AI_API_KEY  API key to store, instead of typing it"
  echo "  CMAI_BIN_DIR         Directory on the PATH for the commands cmai and"
  echo "                       git-branch-ai (default: /usr/local/bin, on Windows ~/bin)"
  echo
  echo "Pass options through a pipe with: curl ... | bash -s -- --non-interactive"
}

# Sets the features from a list such as "commit,branch". Fails for an empty
# list and for an unknown feature.
parse_features() {
  local name
  local names=()
  feature_commit=0
  feature_branch=0
  IFS=', ' read -r -a names <<< "$1"
  [ "${#names[@]}" -gt 0 ] || return 1
  for name in "${names[@]}"; do
    case "${name}" in
      commit) feature_commit=1 ;;
      branch) feature_branch=1 ;;
      *) return 1 ;;
    esac
  done
  features_given=1
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --non-interactive) non_interactive=1 ;;
      --features)
        if [ "$#" -lt 2 ] || ! parse_features "$2"; then
          echo "${C_RED}ERROR:${C_RESET} --features needs a list of these features: commit, branch" >&2
          usage >&2
          exit 1
        fi
        shift
        ;;
      --repos)
        if [ "$#" -lt 2 ] || [ -z "$2" ]; then
          echo "${C_RED}ERROR:${C_RESET} --repos needs a directory" >&2
          usage >&2
          exit 1
        fi
        repo_dirs+=("$2")
        shift
        ;;
      -h|--help) usage; exit 0 ;;
      *)
        echo "${C_RED}ERROR:${C_RESET} unknown option: $1" >&2
        usage >&2
        exit 1
        ;;
    esac
    shift
  done
}

cleanup() {
  if [ -n "${PROGRESS_TTY:-}" ]; then
    printf '\033[?25h' > "${PROGRESS_TTY}" 2>/dev/null || true
  fi
  if [ -n "${tmp_dir}" ]; then
    rm -rf "${tmp_dir}"
  fi
}

is_interactive() {
  [ "${non_interactive}" -eq 0 ] && { [ -t 0 ] || [ -t 1 ]; }
}

code() {
  printf '%s%s%s' "${C_CODE}" "$1" "${C_RESET}"
}

# Shows the output of a command below its action, inside the quote bar.
dim_output() {
  local line
  while IFS= read -r line; do
    if [ "${FANCY}" -eq 1 ]; then
      printf '  %s%s%s %s%s%s\n' "${C_CYAN}" "${BAR}" "${C_RESET}" "${C_DIM}" "${line}" "${C_RESET}"
    else
      printf '    %s%s%s\n' "${C_DIM}" "${line}" "${C_RESET}"
    fi
  done
}

# Prints a detail line below an action, inside the quote bar. $1 = text with
# its color.
detail() {
  if [ "${FANCY}" -eq 1 ]; then
    printf '  %s%s%s %s%s\n' "${C_CYAN}" "${BAR}" "${C_RESET}" "$1" "${C_RESET}"
  else
    printf '    %s%s\n' "$1" "${C_RESET}"
  fi
}

# Prints an empty line that continues the quote bar.
quote_gap() {
  if [ "${FANCY}" -eq 1 ]; then
    echo "  ${C_CYAN}${BAR}${C_RESET}"
  else
    echo
  fi
}

# Shows the output of `cmai --print-config` inside the quote bar: the title in
# bold, then each setting with the names and the values in their own columns
# and colors.
config_output() {
  local line name value width=0 i
  local names=() values=()
  local c_name c_value c_unset
  c_name="${C_COLOR_NAME}"
  c_value="${C_COLOR_VALUE}"
  c_unset="${C_DIM}${C_ITALIC}"
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    [ -n "${line}" ] || continue
    case "${line}" in
      *:) names+=("${line}"); values+=($'\001') ;;
      *:*)
        name="${line%%:*}"
        value="${line#*:}"
        value="${value#"${value%%[![:space:]]*}"}"
        names+=("${name}")
        values+=("${value}")
        [ "${#name}" -le "${width}" ] || width=${#name}
        ;;
      *) names+=("${line}"); values+=($'\002') ;;
    esac
  done
  for ((i = 0; i < ${#names[@]}; i++)); do
    case "${values[i]}" in
      $'\001') detail "${C_BOLD}${names[i]}" ;;
      $'\002') detail "${C_DIM}${names[i]}" ;;
      'Not set') detail "$(printf "  %s%-$((width + 1))s%s  %s%s" "${c_name}" "${names[i]}:" "${C_RESET}" "${c_unset}" "${values[i]}")" ;;
      *) detail "$(printf "  %s%-$((width + 1))s%s  %s%s" "${c_name}" "${names[i]}:" "${C_RESET}" "${c_value}" "${values[i]}")" ;;
    esac
  done
}

# Prints the heading of the next step. $1 = title.
heading() {
  step_number=$((step_number + 1))
  if [ "${FANCY}" -eq 1 ]; then
    printf '\n  %s STEP %s/%s %s  %s\n' "${C_BADGE}" "${step_number}" "${step_total}" "${C_RESET}" "$(styled "$1" "${C_BOLD}")"
  else
    printf '\n%sStep %s:%s %s\n' "${C_BOLD}${C_CYAN}" "${step_number}" "${C_RESET}" "$1"
  fi
}

# Shows a command or an action before it runs. Actions in a row form one quote
# with a bar on the left. Every line of $1 gets the bar; the style of a line
# must end on that line, so that a command over several lines needs code for
# each line.
action() {
  local line first=1
  while IFS= read -r line; do
    if [ "${first}" -eq 1 ] || [ "${FANCY}" -eq 1 ]; then
      echo "  ${C_CYAN}${BAR}${C_RESET} $(styled "${line}" "${C_ITALIC}")"
    else
      echo "    $(styled "${line}" "${C_ITALIC}")"
    fi
    first=0
  done <<< "$1"
}

warning() {
  echo "  ${C_YELLOW}${M_NOTE}${C_BOLD}WARNING:${C_RESET}${C_YELLOW} $1${C_RESET}"
}

error() {
  echo "  ${C_RED}${M_ERROR}${C_BOLD}ERROR:${C_RESET} $1" >&2
}

die() {
  error "$1"
  exit 1
}

abort() {
  echo "  ${C_RED}${M_ERROR}Aborting.${C_RESET}"
  exit 1
}

# Prints the label of a prompt. $1 = question, $2 = hint such as "[Y/n]".
prompt_label() {
  if [ "${FANCY}" -eq 1 ]; then
    prompt_text "$1" "$2"
  elif [ -n "$2" ]; then
    printf '  %s%s %s:%s ' "${C_BOLD}${C_BLUE}" "$1" "$2" "${C_RESET}"
  else
    printf '  %s%s:%s ' "${C_BOLD}${C_BLUE}" "$1" "${C_RESET}"
  fi
}

prompt_text() {
  printf '  %s%s%s%s' "${C_CODE}" "${M_ASK}" "${C_RESET}" "$(styled "$1" "${C_BOLD}")"
  [ -z "$2" ] || printf ' %s%s%s' "${C_DIM}" "$2" "${C_RESET}"
  printf ' %s›%s ' "${C_BLUE}${C_BOLD}" "${C_RESET}"
}

# Ends a prompt with the answer that counts, so that an empty answer or hidden
# input still shows what was chosen. $1 = question, $2 = hint, $3 = answer with
# its color. Plain output shows the answer only when nobody typed it.
prompt_answer() {
  if [ "${FANCY}" -eq 1 ] && is_interactive; then
    # Back to the line of the prompt, which the input has ended.
    printf '\033[1A\r\033[K'
    prompt_text "$1" "$2"
    printf '%s%s\n' "$3" "${C_RESET}"
  elif [ "${FANCY}" -eq 1 ] || ! is_interactive; then
    printf '%s%s\n' "$3" "${C_RESET}"
  fi
}

# Prints the API key $1 hidden except for its last 4 characters.
key_hint() {
  local dots='...'
  [ "${FANCY}" -eq 1 ] && dots='••••'
  if [ "${#1}" -gt 8 ]; then
    printf '%s%s' "${dots}" "${1:${#1}-4}"
  else
    printf '%s' "${dots}"
  fi
}

# Asks a yes/no question. $1 = question, $2 = default answer (y or n).
ask() {
  local question="$1"
  local default="$2"
  local hint='[y/N]'
  local answer=''
  if [ "${default}" = y ]; then
    hint='[Y/n]'
  fi
  prompt_label "${question}" "${hint}"
  if is_interactive; then
    read -r answer < /dev/tty || true
  fi
  if [ -z "${answer}" ]; then
    answer="${default}"
  fi
  case "${answer}" in
    y|Y|yes|Yes|YES)
      if [ "${FANCY}" -eq 1 ]; then prompt_answer "${question}" "${hint}" "${C_GREEN}Yes"; else prompt_answer "${question}" "${hint}" 'Y'; fi
      return 0
      ;;
    *)
      if [ "${FANCY}" -eq 1 ]; then prompt_answer "${question}" "${hint}" "${C_CODE}No"; else prompt_answer "${question}" "${hint}" 'N'; fi
      return 1
      ;;
  esac
}

prompt_step() {
  heading "$1"
  echo
  ask "Run this step?" y || return 1
  echo
}

# The features of this installer, in the order of the picker: commit, branch.
FEATURE_TITLES=('Commit messages' 'Branch names')
FEATURE_NOTES=('git commit starts with a generated message'
               'git branch-ai names and creates a branch')
FEATURE_QUESTIONS=('Set up AI commit messages?' 'Set up AI branch names?')
PICKER_LABEL='Set up'
PICKER_INPUT=/dev/tty   # where the picker reads the keys from
PICKER_CHECKED=()       # 1 for each checked feature, 0 for the others

# Draws the title, cli-kit-style checklist rows and key hints.
# $1 = index of the current row, $2 = note that replaces the key hints.
draw_picker() {
  local current="$1" note="$2"
  local i pointer box name_style box_style width=0
  local marker='>' hint='Up/Down move | Space toggle | Enter confirm' hint_style="${C_DIM}"
  if [ "${FANCY}" -eq 1 ]; then
    marker='❯'
    hint='↑/↓ move · Space toggle · Enter confirm'
  fi
  if [ -n "${note}" ]; then
    hint="${note}"
    hint_style="${C_YELLOW}"
  fi
  for ((i = 0; i < ${#FEATURE_TITLES[@]}; i++)); do
    [ "${#FEATURE_TITLES[i]}" -le "${width}" ] || width=${#FEATURE_TITLES[i]}
  done
  printf '\r  %s%s%s\033[K\n' "${C_BOLD}" "${PICKER_LABEL}" "${C_RESET}"
  for ((i = 0; i < ${#FEATURE_TITLES[@]}; i++)); do
    pointer=' '
    name_style="${C_BOLD}"
    if [ "${i}" -eq "${current}" ]; then
      pointer="${marker}"
      name_style="${C_BOLD}${C_COLOR_NAME}"
    fi
    box='[ ]'
    box_style="${C_DIM}"
    if [ "${PICKER_CHECKED[i]}" -eq 1 ]; then
      box='[x]'
      box_style="${C_GREEN}"
    fi
    printf "\\r  %s%s%s %s%s%s %s%-${width}s%s  %s%s%s\\033[K\\n" \
      "${name_style}" "${pointer}" "${C_RESET}" "${box_style}" "${box}" "${C_RESET}" \
      "${name_style}" "${FEATURE_TITLES[i]}" "${C_RESET}" "${C_DIM}" "${FEATURE_NOTES[i]}" "${C_RESET}"
  done
  printf '\r  %s%s%s\033[K\n' "${hint_style}" "${hint}" "${C_RESET}"
}

# Lets the user check and uncheck the features in PICKER_CHECKED: the arrow
# keys (or k and j) move, space toggles, enter confirms. At least one feature
# stays checked. Removes the picker from the screen at the end.
pick_features() {
  local count=${#FEATURE_TITLES[@]}
  local lines=$((count + 2))
  local current=0 drawn=0 note='' key rest i any
  local timeout=1
  # A fraction of a second needs bash 4. Only a single Escape key waits for it.
  [ "${BASH_VERSINFO[0]}" -lt 4 ] || timeout=0.05

  exec 8< "${PICKER_INPUT}"
  while true; do
    [ "${drawn}" -eq 0 ] || printf '\033[%sA' "${lines}"
    drawn=1
    draw_picker "${current}" "${note}"
    note=''
    # At the end of the input, the picker takes the features as they are.
    IFS= read -r -s -n 1 key <&8 || break
    case "${key}" in
      $'\033')
        # An arrow key is Escape and two more characters.
        rest=''
        IFS= read -r -s -n 2 -t "${timeout}" rest <&8 || true
        case "${rest}" in
          '[A'|'OA') key=k ;;
          '[B'|'OB') key=j ;;
        esac
        ;;
    esac
    case "${key}" in
      k|K) current=$(( (current + count - 1) % count )) ;;
      j|J) current=$(( (current + 1) % count )) ;;
      ' ') PICKER_CHECKED[current]=$((1 - PICKER_CHECKED[current])) ;;
      '')
        any=0
        for ((i = 0; i < count; i++)); do
          any=$((any + PICKER_CHECKED[i]))
        done
        [ "${any}" -eq 0 ] || break
        note='Check at least one feature.'
        ;;
    esac
  done
  exec 8<&-
  printf '\033[%sA\r\033[J' "${lines}"
}

# Sets the features to set up and the number of steps. Without --features, the
# user chooses: with the picker on a terminal, or else with one question for
# each feature. Without prompts, every feature is set up.
select_features() {
  local i chosen=''
  PICKER_CHECKED=("${feature_commit}" "${feature_branch}")
  echo
  if [ "${features_given}" -eq 0 ] && is_interactive; then
    if [ -t 1 ] && [ "${TERM:-dumb}" != dumb ] && { : < "${PICKER_INPUT}"; } 2>/dev/null; then
      pick_features
    else
      for ((i = 0; i < ${#FEATURE_TITLES[@]}; i++)); do
        if ask "${FEATURE_QUESTIONS[i]}" y; then
          PICKER_CHECKED[i]=1
        else
          PICKER_CHECKED[i]=0
        fi
      done
    fi
  fi
  feature_commit="${PICKER_CHECKED[0]}"
  feature_branch="${PICKER_CHECKED[1]}"

  for ((i = 0; i < ${#FEATURE_TITLES[@]}; i++)); do
    if [ "${PICKER_CHECKED[i]}" -eq 1 ]; then
      chosen="${chosen:+${chosen}, }${FEATURE_TITLES[i]}"
    fi
  done
  if [ -z "${chosen}" ]; then
    echo "  ${C_YELLOW}${M_NOTE}No feature chosen. No changes were made.${C_RESET}"
    exit 0
  fi
  printf '  %sSelected features%s: %s%s%s\n' "${C_BOLD}" "${C_RESET}" "${C_GREEN}" "${chosen}" "${C_RESET}"
  # Steps: cmai, API key and configuration; 5 for the hook; 2 for the command.
  step_total=$((3 + feature_commit * 5 + feature_branch * 2))
}

# Reads the API key without echo, so that the key does not stay on the screen
# or in the terminal scrollback.
prompt_api_key() {
  prompt_label "$1" ''
  cmai_api_key=''
  if is_interactive; then
    read -r -s cmai_api_key < /dev/tty || true
    echo
  fi
  # A pasted key can carry spaces or a line end.
  cmai_api_key="${cmai_api_key//[[:space:]]/}"
  if [ -n "${cmai_api_key}" ]; then
    prompt_answer "$1" '' "${C_CODE}$(key_hint "${cmai_api_key}")"
    echo "  ${C_GREEN}${M_OK}Got the API key.${C_RESET}"
  else
    prompt_answer "$1" '' "${C_DIM}none"
  fi
}

# The tilde in the next two functions is literal text, as git config stores it.
# shellcheck disable=SC2088
to_tilde_path() {
  local p="$1"
  if [ "$p" = "$HOME" ]; then
    printf '~'
  elif [ "${p#"$HOME"/}" != "$p" ]; then
    printf '~/%s' "${p#"$HOME"/}"
  else
    printf '%s' "$p"
  fi
}

# shellcheck disable=SC2088
resolve_template_dir() {
  local p="$1"
  case "$p" in
    "~") printf '%s\n' "${HOME}" ;;
    "~/"*) printf '%s/%s\n' "${HOME}" "${p#"~/"}" ;;
    *) printf '%s\n' "$p" ;;
  esac
}

# True for /dir and for C:/dir, the form in which git for Windows stores paths.
is_absolute_path() {
  case "$1" in
    /*|[A-Za-z]:[/\\]*) return 0 ;;
    *) return 1 ;;
  esac
}

prompt_template_dir() {
  local initial="$1"
  local input=''
  local resolved=''

  while true; do
    if is_interactive && [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
      prompt_label 'Template directory' ''
      read -r -e -i "${initial}" input < /dev/tty || true
      prompt_answer 'Template directory' '' "${C_CODE}${input:-${initial}}"
    elif is_interactive; then
      # bash 3.2 (macOS) cannot put the default into the input line.
      prompt_label 'Template directory' "[${initial}]"
      read -r input < /dev/tty || true
      prompt_answer 'Template directory' "[${initial}]" "${C_CODE}${input:-${initial}}"
    else
      prompt_label 'Template directory' ''
      printf '%s\n' "$(code "${initial}")"
      input="${initial}"
    fi

    [ -z "${input}" ] && input="${initial}"
    resolved="$(resolve_template_dir "${input}")"
    if ! is_absolute_path "${resolved}"; then
      error "template directory must be an absolute path."
      if is_interactive; then
        continue
      fi
      return 1
    fi

    template_dir="${resolved}"
    return 0
  done
}

warn_template_dir_not_global() {
  echo
  warning "template directory is not configured globally."
  echo "  ${C_YELLOW}${M_NOTE}The template will not be found automatically.${C_RESET}"
}

# Old cmai versions take an unknown option as the API key and then run
# `git add .`. The check therefore reads the cmai script and does not run it.
cmai_is_current() {
  local option
  cmai_path="$(find_cmai)" || return 1
  [ -r "${cmai_path}" ] || return 1
  for option in "${CMAI_REQUIRED_OPTIONS[@]}"; do
    grep -qF -e "${option})" "${cmai_path}" || return 1
  done
}

# Prints the cmai script in use: the command on the PATH, or else the installed
# copy. The hook looks for cmai in the same order.
find_cmai() {
  hash -r
  if command -v cmai 2>/dev/null; then
    return 0
  fi
  if [ -x "${CMAI_INSTALL_DIR}/git-commit.sh" ]; then
    printf '%s\n' "${CMAI_INSTALL_DIR}/git-commit.sh"
    return 0
  fi
  return 1
}

# True if a cmai script takes the API key from the environment. $1 = script.
cmai_reads_key_from_environment() {
  grep -qF -e 'CMAI_API_KEY' "$1"
}

# Prints one line for each thing in a downloaded cmai script that does not look
# like cmai. $1 = script file. The script is read and parsed, but not run.
# These checks are heuristics: they catch a wrong, broken or crudely modified
# script, but they cannot prove that a script is harmless.
cmai_script_findings() {
  local file="$1"
  local option entry line host

  head -n 1 "${file}" | grep -qE '^#!(/usr)?/bin/(env )?bash' || echo "is not a bash script"
  bash -n "${file}" 2>/dev/null || echo "has a syntax error"
  for option in "${CMAI_REQUIRED_OPTIONS[@]}"; do
    grep -qF -e "${option})" "${file}" || echo "lacks the option ${option}"
  done
  [ "$(wc -c < "${file}")" -le 200000 ] || echo "is larger than expected"
  if ! awk 'length($0) > 1000 { exit 1 }' "${file}"; then
    echo "has very long lines"
  fi
  line="$(LC_ALL=C grep -n -m 1 '[^[:print:][:space:]]' "${file}" | cut -d: -f1 || true)"
  if [ -n "${line}" ]; then
    echo "contains non-ASCII or control characters (line ${line})"
  fi
  for entry in "${CMAI_UNEXPECTED_PATTERNS[@]}"; do
    line="$(LC_ALL=C grep -nE -m 1 -e "${entry#*|}" "${file}" | cut -d: -f1 || true)"
    if [ -n "${line}" ]; then
      echo "${entry%%|*} (line ${line})"
    fi
  done
  while IFS= read -r host; do
    case "${CMAI_KNOWN_HOSTS}" in
      *" ${host} "*) ;;
      *) echo "names the unknown host ${host}" ;;
    esac
  done < <(LC_ALL=C grep -oE 'https?://[^/"'"'"' )]+' "${file}" | sed 's|.*://||; s|:.*||' | sort -u)
  return 0
}

# Writes a cmai setting. The file is private from the moment it is created.
write_cmai_setting() {
  local file="${CMAI_CONFIG_DIR}/$1"
  (
    umask 077
    mkdir -p "${CMAI_CONFIG_DIR}" && printf '%s\n' "$2" > "${file}"
  ) && chmod 700 "${CMAI_CONFIG_DIR}" && chmod 600 "${file}"
}

keychain_title() {
  case "${PLATFORM}" in
    macos) printf 'macOS Keychain' ;;
    windows) printf 'Windows Credential Manager' ;;
    *) printf 'system keyring' ;;
  esac
}

# Runs a command with a time limit of 20 seconds and with the stdin of the
# caller. A keychain tool can wait for a dialog that nobody sees, for example
# in an SSH session or without a default keychain.
limited() {
  local pid
  local started="${SECONDS}"
  "$@" <&0 &
  pid=$!
  while kill -0 "${pid}" 2>/dev/null; do
    if [ $((SECONDS - started)) -ge 20 ]; then
      kill "${pid}" 2>/dev/null
      wait "${pid}" 2>/dev/null || true
      return 124
    fi
    sleep 0.1 2>/dev/null || sleep 1
  done
  wait "${pid}"
}

# True if this system has a keychain that the installer can use.
keychain_exists() {
  local problem default_keychain
  local status=0
  case "${PLATFORM}" in
    macos)
      command -v security >/dev/null 2>&1 || return 1
      # security prints the default keychain as a path in quotes. Without that
      # keychain, every other security command opens a dialog and waits.
      default_keychain="$(limited security default-keychain 2>/dev/null | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')" || return 1
      [ -n "${default_keychain}" ] && [ -e "${default_keychain}" ]
      ;;
    windows)
      command -v powershell.exe >/dev/null 2>&1 && command -v iconv >/dev/null 2>&1 &&
        command -v base64 >/dev/null 2>&1
      ;;
    *)
      command -v secret-tool >/dev/null 2>&1 || return 1
      # Without a Secret Service (server, SSH session), secret-tool reports an error.
      problem="$(limited secret-tool lookup service "${KEYCHAIN_ENTRY}" account "${KEYCHAIN_ACCOUNT}" 2>&1 >/dev/null)" || status=$?
      [ -z "${problem}" ] && [ "${status}" -le 1 ]
      ;;
  esac
}

# Prints the PowerShell script that writes, reads or deletes a generic
# credential in the Windows Credential Manager. The action and its values are
# in the environment variables CMAI_KEYCHAIN_ACTION, _TARGET, _USER and _SECRET.
windows_credential_script() {
  cat <<'POWERSHELL_EOF'
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
public static class CmaiCredential {
  [StructLayout(LayoutKind.Sequential)]
  struct Credential {
    public uint Flags; public uint Type; public IntPtr TargetName; public IntPtr Comment;
    public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
    public uint BlobSize; public IntPtr Blob; public uint Persist; public uint AttributeCount;
    public IntPtr Attributes; public IntPtr TargetAlias; public IntPtr UserName;
  }
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CredReadW(string target, uint type, uint flags, out IntPtr credential);
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CredWriteW(ref Credential credential, uint flags);
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CredDeleteW(string target, uint type, uint flags);
  [DllImport("advapi32.dll")]
  static extern void CredFree(IntPtr credential);
  public static string Read(string target) {
    IntPtr pointer;
    if (!CredReadW(target, 1, 0, out pointer)) { return null; }
    try {
      Credential credential = (Credential)Marshal.PtrToStructure(pointer, typeof(Credential));
      return Marshal.PtrToStringUni(credential.Blob, (int)credential.BlobSize / 2);
    } finally { CredFree(pointer); }
  }
  public static void Write(string target, string user, string secret) {
    byte[] blob = Encoding.Unicode.GetBytes(secret);
    Credential credential = new Credential();
    credential.Type = 1;     // generic credential
    credential.Persist = 2;  // kept for this user on this computer
    credential.TargetName = Marshal.StringToCoTaskMemUni(target);
    credential.UserName = Marshal.StringToCoTaskMemUni(user);
    credential.BlobSize = (uint)blob.Length;
    credential.Blob = Marshal.AllocCoTaskMem(blob.Length);
    try {
      Marshal.Copy(blob, 0, credential.Blob, blob.Length);
      if (!CredWriteW(ref credential, 0)) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
    } finally {
      Marshal.FreeCoTaskMem(credential.TargetName);
      Marshal.FreeCoTaskMem(credential.UserName);
      Marshal.FreeCoTaskMem(credential.Blob);
    }
  }
  public static void Delete(string target) { CredDeleteW(target, 1, 0); }
}
'@
switch ($env:CMAI_KEYCHAIN_ACTION) {
  'write' { [CmaiCredential]::Write($env:CMAI_KEYCHAIN_TARGET, $env:CMAI_KEYCHAIN_USER, $env:CMAI_KEYCHAIN_SECRET) }
  'read' {
    $secret = [CmaiCredential]::Read($env:CMAI_KEYCHAIN_TARGET)
    if ($null -eq $secret) { exit 1 }
    [Console]::Out.Write($secret)
  }
  'delete' { [CmaiCredential]::Delete($env:CMAI_KEYCHAIN_TARGET) }
}
POWERSHELL_EOF
}

# Runs the credential script. $1 = action, $2 = secret for the action write.
run_windows_credential() {
  local script
  # -EncodedCommand takes the script as base64 of UTF-16, which needs no quoting.
  script="$(windows_credential_script | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\r\n')" || return 1
  # Git Bash rewrites arguments and variables that look like a path. The
  # MSYS settings keep the script and a secret that starts with a slash as they are.
  CMAI_KEYCHAIN_ACTION="$1" CMAI_KEYCHAIN_TARGET="${KEYCHAIN_ENTRY}" CMAI_KEYCHAIN_USER="${KEYCHAIN_ACCOUNT}" \
    CMAI_KEYCHAIN_SECRET="${2:-}" MSYS2_ENV_CONV_EXCL='CMAI_KEYCHAIN_SECRET' \
    MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' \
    limited powershell.exe -NoProfile -NonInteractive -EncodedCommand "${script}"
}

# Stores the secret $1 in the system keychain. The secret goes to the keychain
# tool on stdin or in the environment and never as a command argument, because
# other local users can read the arguments of a running process.
keychain_set() {
  case "${PLATFORM}" in
    macos)
      # `security -i` reads its command from stdin. Its quoting is simple, so
      # only a secret without quote, backslash and space goes this way.
      case "$1" in
        *[!A-Za-z0-9._~+/=:@%-]*) return 1 ;;
      esac
      printf 'add-generic-password -U -s "%s" -a "%s" -l "%s" -w "%s"\n' \
        "${KEYCHAIN_ENTRY}" "${KEYCHAIN_ACCOUNT}" "${KEYCHAIN_LABEL}" "$1" | limited security -i >/dev/null
      ;;
    windows)
      run_windows_credential write "$1" >/dev/null
      ;;
    *)
      printf '%s' "$1" | limited secret-tool store --label="${KEYCHAIN_LABEL}" \
        service "${KEYCHAIN_ENTRY}" account "${KEYCHAIN_ACCOUNT}"
      ;;
  esac
}

# Prints the secret from the system keychain.
keychain_get() {
  case "${PLATFORM}" in
    macos)
      limited security find-generic-password -s "${KEYCHAIN_ENTRY}" -a "${KEYCHAIN_ACCOUNT}" -w 2>/dev/null
      ;;
    windows)
      run_windows_credential read 2>/dev/null | tr -d '\r'
      ;;
    *)
      limited secret-tool lookup service "${KEYCHAIN_ENTRY}" account "${KEYCHAIN_ACCOUNT}" 2>/dev/null
      ;;
  esac
}

# keychain_exists with progress.
keychain_available() {
  with_progress line "Looking for the $(keychain_title)" 'found' 'not available' keychain_exists
}

# keychain_get with progress.
keychain_read() {
  with_progress line "Reading the API key from the $(keychain_title)" 'done' 'no key found' keychain_get
}

# Stores the API key $1 and checks that the keychain returns it.
keychain_store() {
  keychain_set "$1" && [ "$(keychain_get || true)" = "$1" ]
}

keychain_delete() {
  case "${PLATFORM}" in
    macos)
      limited security delete-generic-password -s "${KEYCHAIN_ENTRY}" -a "${KEYCHAIN_ACCOUNT}" >/dev/null 2>&1
      ;;
    windows)
      run_windows_credential delete >/dev/null 2>&1
      ;;
    *)
      limited secret-tool clear service "${KEYCHAIN_ENTRY}" account "${KEYCHAIN_ACCOUNT}" 2>/dev/null
      ;;
  esac
}

# Prints the editor command that git starts for a commit message.
detect_editor() {
  local editor
  editor="$(git var GIT_EDITOR 2>/dev/null || true)"
  if [ -z "${editor}" ]; then
    editor="${VISUAL:-${EDITOR:-}}"
  fi
  printf '%s' "${editor}"
}

# Prints vim, nvim or other for an editor command. Follows symbolic links such
# as the Debian `editor` alternative.
editor_kind() {
  local command_name="${1%% *}"
  local resolved
  resolved="$(command -v -- "${command_name}" 2>/dev/null || true)"
  if [ -n "${resolved}" ]; then
    resolved="$(readlink -f -- "${resolved}" 2>/dev/null || printf '%s' "${resolved}")"
  fi
  case "$(basename -- "${resolved:-${command_name}}")" in
    nvim*) echo nvim ;;
    vim*|gvim*|vi|view) echo vim ;;
    *) echo other ;;
  esac
}

# Prints the config file that Vim or Neovim loads at startup. Fails for Neovim
# with init.lua, because init.lua cannot take the Vim script snippet as it is.
editor_config_path() {
  local config_home="${XDG_CONFIG_HOME:-${HOME}/.config}"
  local candidate
  if [ "$1" = nvim ]; then
    [ ! -f "${config_home}/nvim/init.lua" ] || return 1
    printf '%s\n' "${config_home}/nvim/init.vim"
    return 0
  fi
  # Vim loads only the first vimrc that exists, so a new ~/.vimrc would hide
  # an existing vimrc at one of the other locations.
  for candidate in "${HOME}/.vimrc" "${HOME}/.vim/vimrc" "${config_home}/vim/vimrc"; do
    if [ -f "${candidate}" ]; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done
  printf '%s\n' "${HOME}/.vimrc"
}

print_snippet() {
  local line
  while IFS= read -r line; do
    if [ "${FANCY}" -eq 1 ]; then
      printf '  %s%s%s %s%s%s\n' "${C_ROSE}" "${BAR}" "${C_RESET}" "${C_CODE}" "${line}" "${C_RESET}"
    else
      printf '  %s%s%s%s\n' "${C_ITALIC}" "${C_CODE}" "${line}" "${C_RESET}"
    fi
  done <<< "$1"
}

detect_platform() {
  case "${OSTYPE:-}" in
    linux*) PLATFORM=linux ;;
    darwin*) PLATFORM=macos ;;
    msys*|cygwin*) PLATFORM=windows ;;
    *)
      echo "${C_RED}This installer supports Linux, macOS and Windows (Git Bash). Aborting without changes.${C_RESET}" >&2
      exit 1
      ;;
  esac
}

platform_title() {
  case "${PLATFORM}" in
    macos) printf 'macOS' ;;
    windows) printf 'Windows' ;;
    *) printf 'Linux' ;;
  esac
}

check_requirements() {
  local tool hint
  local missing=()

  # cmai needs curl and jq to call the API.
  for tool in git curl jq; do
    command -v "${tool}" >/dev/null 2>&1 || missing+=("${tool}")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    case "${PLATFORM}" in
      macos) hint="brew install ${missing[*]}" ;;
      windows) hint="winget install jqlang.jq (then open a new Git Bash window)" ;;
      *) hint="sudo apt install ${missing[*]}, or the package manager of your distribution" ;;
    esac
    echo "${C_RED}ERROR:${C_RESET} required but not found in PATH: ${missing[*]}. Aborting without changes." >&2
    echo "Install with, for example: ${hint}" >&2
    exit 1
  fi
}

# Downloads the latest cmai into a temporary directory and checks the script.
# Sets downloaded_script. Fails if the user does not accept a script with
# unexpected content.
# Downloads the latest cmai into a temporary directory and sets
# downloaded_script. Returns 1 if the download fails.
fetch_cmai() {
  local src_dir

  if ! command -v mktemp >/dev/null 2>&1; then
    error "mktemp is required to install $(code "cmai")."
    echo "  ${C_RED}${M_ERROR}Please install $(code "cmai")${C_RED} manually first. Aborting.${C_RESET}" >&2
    exit 1
  fi
  tmp_dir="$(mktemp -d)"
  src_dir="${tmp_dir}/cmai"
  downloaded_script="${src_dir}/git-commit.sh"

  action "$(code "git clone --depth 1 ${CMAI_REPO} ${src_dir}")"
  if ! with_progress quote "Downloading cmai" 'done' 'failed' \
    git clone --quiet --depth 1 --template= "${CMAI_REPO}" "${src_dir}" < /dev/null 2>&1 | dim_output ||
    [ ! -f "${downloaded_script}" ]; then
    return 1
  fi
}

# Checks the downloaded cmai and shows what the check found. Returns 1 if the
# script has unexpected content.
check_downloaded_cmai() {
  local findings finding commit

  commit="$(git -C "$(dirname "${downloaded_script}")" log -1 --format='%h from %cd' --date=short 2>/dev/null || true)"
  action "Checking $(code "git-commit.sh") (commit ${commit:-unknown}) for unexpected content"
  findings="$(cmai_script_findings "${downloaded_script}")"
  if [ -z "${findings}" ]; then
    detail "${C_DIM}Nothing unexpected found."
    return 0
  fi
  echo
  warning "the downloaded $(code "cmai")${C_YELLOW} script does not look as expected. The script:"
  while IFS= read -r finding; do
    detail "${C_YELLOW}- ${finding}"
  done <<< "${findings}"
  echo "  ${C_YELLOW}${M_NOTE}Review ${CMAI_REPO%.git} before you continue.${C_RESET}"
  echo
  return 1
}

download_cmai() {
  if ! fetch_cmai; then
    die "failed to download $(code "cmai"). Please install it manually first and re-run this script. Aborting."
  fi
  check_downloaded_cmai || ask "Install this script anyway?" n
}

remove_download() {
  action "Removing $(code "${tmp_dir}")"
  rm -rf "${tmp_dir}"
  tmp_dir=''
}

# Installs the downloaded script with the layout of the cmai install script: a
# copy in the home directory and the cmai command in a directory on the PATH.
install_downloaded_cmai() {
  local target="${CMAI_INSTALL_DIR}/git-commit.sh"

  action "$(code "mkdir -p ${CMAI_INSTALL_DIR}")"
  action "$(code "cp ${downloaded_script} ${target}")"
  if ! mkdir -p "${CMAI_INSTALL_DIR}" || ! cp "${downloaded_script}" "${target}" || ! chmod +x "${target}"; then
    die "failed to copy $(code "cmai") to $(code "${CMAI_INSTALL_DIR}"). Aborting."
  fi
  if ! link_command cmai "${target}"; then
    warning "could not put $(code "cmai")${C_YELLOW} on the PATH. The hook and $(code "git branch-ai")${C_YELLOW} work without it."
    echo "  ${C_YELLOW}${M_NOTE}To run cmai yourself, use${C_RESET} $(code "$(to_tilde_path "${target}")")${C_YELLOW}.${C_RESET}"
  fi
  remove_download

  if ! cmai_is_current; then
    error "failed to install $(code "cmai")."
    if command -v cmai >/dev/null 2>&1; then
      echo "  ${C_RED}${M_ERROR}$(command -v cmai) comes first on the PATH and is an older version.${C_RESET}" >&2
    fi
    echo "  ${C_RED}${M_ERROR}Please fix this and re-run this script. Aborting.${C_RESET}" >&2
    exit 1
  fi
  echo "  ${C_GREEN}${M_OK}Done.${C_RESET}"
}

step_install_cmai() {
  local title

  if cmai_is_current; then
    heading "Install $(code "cmai")"
    echo
    echo "  ${C_GREEN}${M_OK}${C_RESET}$(code "cmai")${C_GREEN} is already installed.${C_RESET}"
    update_installed_cmai
    update_cmai_for_keychain
    return 0
  fi

  if find_cmai >/dev/null 2>&1; then
    title="Update $(code "cmai") (the installed version lacks options that this setup needs)"
  else
    title="Install $(code "cmai")"
  fi
  if ! prompt_step "${title}"; then
    abort
  fi
  if ! download_cmai; then
    echo "  ${C_RED}${M_ERROR}$(code "cmai")${C_RED} was not installed. Aborting.${C_RESET}"
    exit 1
  fi
  install_downloaded_cmai
}

# Updates a cmai that this installer (or the install script of cmai) installed
# to the latest version, if the latest version differs and the content check
# finds nothing. cmai has no version number, so a different script counts as a
# newer one. A cmai from another source stays as it is. A failed download keeps
# the installed cmai.
update_installed_cmai() {
  local installed="${CMAI_INSTALL_DIR}/git-commit.sh"

  if [ ! -f "${installed}" ] || ! cmp -s "${cmai_path}" "${installed}"; then
    echo "  ${C_DIM}$(code "${cmai_path}")${C_DIM} is not from this installer and is not updated.${C_RESET}"
    return 0
  fi
  echo
  echo "  Looking for a newer $(code "cmai"):"
  if ! fetch_cmai; then
    warning "failed to download $(code "cmai")${C_YELLOW}. Keeping the installed cmai."
    remove_download
    return 0
  fi
  quote_gap
  if cmp -s "${downloaded_script}" "${installed}"; then
    cmai_is_latest=1
    detail "$(code "cmai")${C_GREEN} is the latest version."
    remove_download
    return 0
  fi
  detail "A newer $(code "cmai") is available."
  if ! check_downloaded_cmai; then
    echo "  ${C_YELLOW}${M_NOTE}Keeping the installed cmai.${C_RESET}"
    remove_download
    return 0
  fi
  if ! ask "Update cmai?" y; then
    echo "  ${C_YELLOW}${M_NOTE}Keeping the installed cmai.${C_RESET}"
    remove_download
    return 0
  fi
  install_downloaded_cmai
  cmai_is_latest=1
}

# The system keychain can keep the API key only if cmai takes the key from the
# environment. If the installed cmai cannot do that, a newer one may.
update_cmai_for_keychain() {
  if cmai_reads_key_from_environment "${cmai_path}" || ! keychain_available; then
    return 0
  fi
  echo
  echo "  The installed cmai cannot take the API key from the $(keychain_title)."
  if [ "${cmai_is_latest}" -eq 1 ]; then
    echo "  ${C_YELLOW}${M_NOTE}The latest cmai cannot do this either. The API key stays in a file that only you can read.${C_RESET}"
    return 0
  fi
  if ! ask "Look for a newer cmai?" y; then
    return 0
  fi
  if ! download_cmai; then
    echo "  ${C_YELLOW}${M_NOTE}Keeping the installed cmai.${C_RESET}"
    remove_download
  elif cmai_reads_key_from_environment "${downloaded_script}"; then
    install_downloaded_cmai
  else
    echo "  ${C_YELLOW}${M_NOTE}The latest cmai cannot do this either. The API key stays in a file that only you can read.${C_RESET}"
    remove_download
  fi
}

# Prints the directory that gets the commands cmai and git-branch-ai.
cmai_bin_dir() {
  if [ -n "${CMAI_BIN_DIR:-}" ]; then
    printf '%s\n' "${CMAI_BIN_DIR}"
  elif [ "${PLATFORM}" = windows ]; then
    # Git Bash has ~/bin on its PATH.
    printf '%s\n' "${HOME}/bin"
  else
    printf '%s\n' '/usr/local/bin'
  fi
}

# Puts a command on the PATH. $1 = name of the command, $2 = installed script.
# Needs sudo only if the directory is not writable.
link_command() {
  local target="$2"
  local bin_dir link
  bin_dir="$(cmai_bin_dir)"
  link="${bin_dir}/$1"

  if [ "${link}" -ef "${target}" ]; then
    detail "${C_DIM}${link} already points to ${target}."
  elif [ "${PLATFORM}" = windows ]; then
    # Git Bash needs special rights for a symbolic link, so the command is a copy.
    action "$(code "cp ${target} ${link}")"
    mkdir -p "${bin_dir}" && cp "${target}" "${link}"
  elif mkdir -p "${bin_dir}" 2>/dev/null && [ -w "${bin_dir}" ]; then
    action "$(code "ln -sf ${target} ${link}")"
    ln -sf "${target}" "${link}"
  elif command -v sudo >/dev/null 2>&1; then
    if [ ! -d "${bin_dir}" ]; then
      action "$(code "sudo mkdir -p ${bin_dir}")"
      sudo mkdir -p "${bin_dir}" < /dev/null || return 1
    fi
    action "$(code "sudo ln -sf ${target} ${link}")"
    sudo ln -sf "${target}" "${link}" < /dev/null
  else
    error "$(code "${bin_dir}") is not writable and $(code "sudo") was not found."
    return 1
  fi
}

step_api_key() {
  local prompt='API key (optional, input is hidden)'

  heading "Configure API key for $(code "cmai")"
  echo
  if [ -s "${CMAI_CONFIG_DIR}/config" ] || [ -s "${KEYCHAIN_FILE}" ]; then
    echo "  ${C_GREEN}${M_OK}An API key is already stored.${C_RESET}"
    prompt='New API key (empty keeps the stored key, input is hidden)'
  fi
  if [ -n "${MITTWALD_AI_API_KEY:-}" ]; then
    echo "  ${C_GREEN}${M_OK}Found a key in${C_RESET} $(code "MITTWALD_AI_API_KEY")${C_GREEN}: $(key_hint "${MITTWALD_AI_API_KEY}")${C_RESET}"
    if ask "Use this key?" y; then
      cmai_api_key="${MITTWALD_AI_API_KEY}"
      echo "  ${C_GREEN}${M_OK}Using the key from${C_RESET} $(code "MITTWALD_AI_API_KEY")${C_GREEN}.${C_RESET}"
    else
      prompt_api_key "${prompt}"
    fi
  else
    prompt_api_key "${prompt}"
  fi
  # A pasted key can carry spaces or a line end.
  cmai_api_key="${cmai_api_key//[[:space:]]/}"
}

# Stores the API key from step 2. The key goes into the system keychain where
# that is possible, and a key that is in the key file of cmai moves there too.
# Otherwise the key is in the key file, which only the user can read.
store_api_key() {
  local key="${cmai_api_key}"
  local key_file="${CMAI_CONFIG_DIR}/config"
  local question
  local can_use_keychain=0

  question="Store the API key in the $(keychain_title)?"
  if cmai_reads_key_from_environment "${cmai_path}" && keychain_available; then
    can_use_keychain=1
    if [ -z "${key}" ] && [ -s "${key_file}" ]; then
      key="$(cat "${key_file}")"
      question="Move the stored API key into the $(keychain_title)?"
    fi
  elif [ -z "${key}" ] && [ -s "${KEYCHAIN_FILE}" ]; then
    # The key is in the keychain, but this cmai cannot take it from there.
    key="$(keychain_read || true)"
    cmai_api_key="${key}"
  fi

  if [ -z "${key}" ]; then
    if [ -s "${KEYCHAIN_FILE}" ]; then
      keychain_api_key="$(keychain_read || true)"
      echo "  ${C_GREEN}${M_OK}Keeping the API key in the $(keychain_title).${C_RESET}"
    elif [ -s "${key_file}" ]; then
      echo "  ${C_GREEN}${M_OK}Keeping the stored API key.${C_RESET}"
    else
      echo "  ${C_YELLOW}${M_NOTE}No API key set. Re-run this installer to store a key later.${C_RESET}"
    fi
    return 0
  fi

  if [ "${can_use_keychain}" -eq 1 ] && ask "${question}" y; then
    action "Storing API key in the $(keychain_title)"
    if with_progress quote 'Writing the key and reading it back' 'done' 'failed' keychain_store "${key}"; then
      if ! write_cmai_setting keychain "${KEYCHAIN_ENTRY}"; then
        die "failed to write $(code "${KEYCHAIN_FILE}"). Aborting."
      fi
      if [ -e "${key_file}" ]; then
        action "Removing $(code "$(to_tilde_path "${key_file}")")"
        rm -f "${key_file}"
      fi
      keychain_api_key="${key}"
      return 0
    fi
    warning "could not store the API key in the $(keychain_title). The key goes into a file."
  fi

  if [ -n "${cmai_api_key}" ]; then
    action "Writing API key to $(code "$(to_tilde_path "${key_file}")") (only you can read this file)"
    if ! write_cmai_setting config "${key}"; then
      die "failed to store the API key. Aborting."
    fi
  else
    echo "  ${C_GREEN}${M_OK}Keeping the stored API key.${C_RESET}"
  fi
  if [ -e "${KEYCHAIN_FILE}" ]; then
    with_progress line "Removing the API key from the $(keychain_title)" 'done' 'failed' keychain_delete || true
    rm -f "${KEYCHAIN_FILE}"
  fi
}

step_configure_cmai() {
  local preview_cmd
  local cmai_cmd=("${cmai_path}" --clear-model-options
                  --use-custom "${AI_BASE_URL}"
                  --model "${AI_MODEL}"
                  --temperature 0.7
                  --top-p 0.8
                  --presence-penalty 1.5
                  --max-output-tokens "${AI_MAX_OUTPUT_TOKENS}"
                  --extra-body "${AI_EXTRA_BODY}"
                  --print-config)

  if ! prompt_step "Configure $(code "cmai") to use mittwald AI"; then
    abort
  fi

  store_api_key

  preview_cmd="$(code "cmai --clear-model-options")
$(code "     --use-custom        \"${AI_BASE_URL}\"")
$(code "     --model             \"${AI_MODEL}\"")
$(code "     --temperature       0.7")
$(code "     --top-p             0.8")
$(code "     --presence-penalty  1.5")
$(code "     --max-output-tokens ${AI_MAX_OUTPUT_TOKENS}")
$(code "     --extra-body        '${AI_EXTRA_BODY}'")
$(code "     --print-config")"
  action "${preview_cmd}"
  quote_gap
  # With the key from the keychain in the environment, cmai reports the key as set.
  if ! CMAI_API_KEY="${keychain_api_key}" "${cmai_cmd[@]}" < /dev/null 2>&1 | config_output; then
    die "failed to configure $(code "cmai"). Aborting."
  fi
  # cmai exits on --print-config before persisting --max-output-tokens, so save it directly.
  if ! write_cmai_setting max_output_tokens "${AI_MAX_OUTPUT_TOKENS}"; then
    die "failed to store the output token limit. Aborting."
  fi
  echo "  ${C_GREEN}${M_OK}Done.${C_RESET}"
}

step_template_dir() {
  local existing_dir resolved_existing_dir hooks_path

  existing_dir="$(git config --global --get init.templatedir || true)"
  heading "Configure template directory"
  echo
  if [ -n "${existing_dir}" ]; then
    resolved_existing_dir="$(resolve_template_dir "${existing_dir}")"
    printf '  %sConfigured template directory:%s %s\n' "${C_BOLD}" "${C_RESET}" "$(code "${existing_dir}")"
    if ask "Use this directory?" y; then
      if ! is_absolute_path "${resolved_existing_dir}"; then
        error "configured template directory must be an absolute path."
        if ! prompt_template_dir "${HOME}/.git-templates"; then
          abort
        fi
        warn_template_dir_not_global
      else
        template_dir="${resolved_existing_dir}"
      fi
    else
      if ! prompt_template_dir "${existing_dir}"; then
        abort
      fi
      if [ "${template_dir}" != "${resolved_existing_dir}" ]; then
        warn_template_dir_not_global
      fi
    fi
    echo "  ${C_GREEN}${M_OK}Using the template directory${C_RESET} $(code "$(to_tilde_path "${template_dir}")")${C_GREEN}.${C_RESET}"
  else
    if ! prompt_template_dir "${HOME}/.git-templates"; then
      abort
    fi
    action "Creating $(code "${template_dir}")"
    if ! mkdir -p "${template_dir}"; then
      die "failed to create $(code "${template_dir}"). Aborting."
    fi
    # The form ~/dir is the same on every system, also for git on Windows.
    action "$(code "git config --global init.templatedir '$(to_tilde_path "${template_dir}")'")"
    git config --global init.templatedir "$(to_tilde_path "${template_dir}")"
  fi

  hooks_path="$(git config --global --get core.hooksPath || git config --system --get core.hooksPath || true)"
  if [ -n "${hooks_path}" ]; then
    echo
    warning "$(code "core.hooksPath")${C_YELLOW} is set to $(code "${hooks_path}")${C_YELLOW}."
    echo "  ${C_YELLOW}${M_NOTE}Git then ignores the hooks of a repository, so the hook from the template will not run.${C_RESET}"
  fi
}

# True if the hooks are links to HOOK_SOURCE. Windows has no symbolic links
# without extra rights, so there the template and each repository keep a copy.
links_hooks() {
  [ "${PLATFORM}" != windows ]
}

# True if $1 is a link to HOOK_SOURCE.
is_hook_link() {
  [ -L "$1" ] && [ "$(readlink "$1")" = "${HOOK_SOURCE}" ]
}

# True if $1 is a hook from this installer, also an older one.
is_installer_hook() {
  grep -qF -e "${HOOK_SIGNATURE}" -e "${HOOK_SIGNATURE_OLD}" "$1" 2>/dev/null
}

# True if the hook $1 needs no change.
hook_is_current() {
  if links_hooks; then
    is_hook_link "$1" && [ "$(cat "${HOOK_SOURCE}" 2>/dev/null)" = "$(hook_content)" ]
  else
    [ ! -L "$1" ] && [ "$(cat "$1" 2>/dev/null)" = "$(hook_content)" ]
  fi
}

# Writes a script of this installer. $1 = function that prints the script,
# $2 = file. A git command that runs the script meanwhile reads the old or the
# new file, never a partly written one.
write_script() {
  local tmp_file="$2.tmp.$$"
  action "Writing $(code "$(to_tilde_path "$2")")"
  if mkdir -p "$(dirname "$2")" &&
    "$1" > "${tmp_file}" &&
    chmod +x "${tmp_file}" &&
    mv -f "${tmp_file}" "$2"; then
    return 0
  fi
  rm -f "${tmp_file}"
  return 1
}

# Puts the hook at $1: a link to HOOK_SOURCE, or on Windows a copy.
# $2 = quiet: do not show the action.
place_hook() {
  local target="$1"
  local quiet="${2:-}"
  if links_hooks; then
    [ -n "${quiet}" ] || action "$(code "ln -sf $(to_tilde_path "${HOOK_SOURCE}") $(to_tilde_path "${target}")")"
    rm -f "${target}" && ln -s "${HOOK_SOURCE}" "${target}"
  else
    [ -n "${quiet}" ] || action "Writing $(code "$(to_tilde_path "${target}")")"
    rm -f "${target}" && hook_content > "${target}" && chmod +x "${target}"
  fi
}

step_install_hook() {
  local hook_dir="${template_dir}/hooks"
  local display_hook_path title

  hook_path="${hook_dir}/prepare-commit-msg"
  display_hook_path="$(to_tilde_path "${hook_path}")"
  if links_hooks; then
    title="Link $(code "${display_hook_path}") to $(code "$(to_tilde_path "${HOOK_SOURCE}")")"
  else
    title="Write $(code "${display_hook_path}")"
  fi

  if hook_is_current "${hook_path}"; then
    heading "${title}"
    echo
    echo "  $(code "${hook_path}") ${C_GREEN}is already up to date.${C_RESET}"
    return 0
  elif [ ! -e "${hook_path}" ] && [ ! -L "${hook_path}" ]; then
    if ! prompt_step "${title}"; then
      abort
    fi
  elif is_hook_link "${hook_path}" || is_installer_hook "${hook_path}"; then
    if links_hooks; then
      title="Update the hook and link $(code "${display_hook_path}") to $(code "$(to_tilde_path "${HOOK_SOURCE}")")"
    else
      title="Update $(code "${display_hook_path}")"
    fi
    if ! prompt_step "${title}"; then
      abort
    fi
  else
    # A hook from another source. It is not replaced without an explicit yes.
    heading "${title}"
    echo
    warning "$(code "${hook_path}")${C_YELLOW} already exists and was not written by this installer."
    echo "  ${C_YELLOW}${M_NOTE}Overwriting removes your existing hook.${C_RESET}"
    echo
    if ! ask "Overwrite the existing hook?" n; then
      echo "  ${C_YELLOW}${M_NOTE}Kept the existing hook. The commit message hook is not installed.${C_RESET}"
      echo "  ${C_RED}${M_ERROR}To install it, move the existing hook away or merge both by hand, then re-run this script. Aborting.${C_RESET}"
      exit 1
    fi
  fi

  if ! mkdir -p "${hook_dir}"; then
    die "failed to create $(code "${hook_dir}"). Aborting."
  fi
  if links_hooks && ! write_script hook_content "${HOOK_SOURCE}"; then
    die "failed to write $(code "${HOOK_SOURCE}"). Aborting."
  fi
  if ! place_hook "${hook_path}"; then
    die "failed to write $(code "${hook_path}"). Aborting."
  fi
  echo "  ${C_GREEN}${M_OK}Done.${C_RESET}"
}

# Prints the hooks directory of the repository in the current directory and of
# each repository in the directories of --repos, each once. A repository with
# its own core.hooksPath keeps its hooks and is left out.
find_repo_hook_dirs() {
  local dir git_path repo common_dir
  {
    git rev-parse --show-toplevel 2>/dev/null || true
    for dir in ${repo_dirs[@]+"${repo_dirs[@]}"}; do
      dir="$(resolve_template_dir "${dir}")"
      [ -d "${dir}" ] || continue
      find "${dir}" -maxdepth "${REPO_SEARCH_DEPTH}" \( -name node_modules -o -name vendor \) -prune \
        -o -name .git -prune -print 2>/dev/null |
        while IFS= read -r git_path; do
          dirname "${git_path}"
        done
    done
  } | while IFS= read -r repo; do
    [ -n "${repo}" ] || continue
    if git -C "${repo}" config --local --get core.hooksPath >/dev/null 2>&1; then
      continue
    fi
    # Worktrees and submodules resolve to the git directory that keeps the hooks.
    common_dir="$(cd "${repo}" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd)" ||
      continue
    printf '%s/hooks\n' "${common_dir}"
  done | sort -u
}

# The number of repositories that step 6 lists by name.
REPO_LIST_LIMIT=10

step_link_repos() {
  local hooks_dir hook title
  local linked=0
  local shown=0
  local failed=0
  local candidates=()

  if links_hooks; then
    title="Link the hook in your repositories"
  else
    title="Update the hook in your repositories"
  fi

  while IFS= read -r hooks_dir; do
    hook="${hooks_dir}/prepare-commit-msg"
    if hook_is_current "${hook}"; then
      linked=$((linked + 1))
    elif is_hook_link "${hook}" || is_installer_hook "${hook}"; then
      candidates+=("${hook}")
    fi
  done < <(with_progress line 'Looking for repositories with the hook' 'done' 'failed' find_repo_hook_dirs)

  heading "${title}"
  echo
  if [ "${#candidates[@]}" -eq 0 ]; then
    if [ "${#repo_dirs[@]}" -eq 0 ] && [ "${linked}" -eq 0 ]; then
      echo "  No repository to check. Pass $(code "--repos DIR") to look for repositories in DIR."
    elif links_hooks; then
      echo "  ${C_GREEN}${M_OK}No repository has an old copy of the hook${C_RESET} (${linked} linked)."
    else
      echo "  ${C_GREEN}${M_OK}No repository has an old copy of the hook${C_RESET} (${linked} up to date)."
    fi
    return 0
  fi

  if links_hooks; then
    echo "  These repositories have a copy of the hook from this installer. A link"
    echo "  instead of the copy gets them every future update of the hook:"
  else
    echo "  These repositories have an old copy of the hook from this installer:"
  fi
  echo
  for hook in "${candidates[@]}"; do
    if [ "${shown}" -ge "${REPO_LIST_LIMIT}" ]; then
      echo "  ... and $((${#candidates[@]} - shown)) more"
      break
    fi
    echo "  $(code "$(to_tilde_path "${hook}")")"
    shown=$((shown + 1))
  done
  echo
  if ! ask "Run this step?" y; then
    echo "  ${C_YELLOW}${M_NOTE}Skipped.${C_RESET}"
    return 0
  fi
  echo
  if links_hooks; then
    action "$(code "ln -sf $(to_tilde_path "${HOOK_SOURCE}") <repository>/.git/hooks/prepare-commit-msg")"
  else
    action "Writing $(code "<repository>/.git/hooks/prepare-commit-msg")"
  fi
  for hook in "${candidates[@]}"; do
    if ! place_hook "${hook}" quiet; then
      warning "failed to write $(code "${hook}")${C_YELLOW}."
      failed=$((failed + 1))
    fi
  done
  echo "  ${C_GREEN}${M_OK}Done${C_RESET} ($((${#candidates[@]} - failed)) of ${#candidates[@]} repositories)."
}

# True if $1 is a command from this installer.
is_installer_command() {
  grep -qF -e "${HOOK_SIGNATURE}" "$1" 2>/dev/null
}

# True if the command git branch-ai needs no change: the script is the current
# one, and the directory on the PATH has a link to it (on Windows a copy).
branch_command_is_current() {
  local link
  link="$(cmai_bin_dir)/${BRANCH_COMMAND}"
  [ -x "${BRANCH_COMMAND_SOURCE}" ] || return 1
  [ "$(cat "${BRANCH_COMMAND_SOURCE}" 2>/dev/null)" = "$(branch_command_content)" ] || return 1
  if [ "${PLATFORM}" = windows ]; then
    cmp -s "${link}" "${BRANCH_COMMAND_SOURCE}"
  else
    [ "${link}" -ef "${BRANCH_COMMAND_SOURCE}" ]
  fi
}

# Puts git-branch-ai into the directory on the PATH, where git finds it as
# `git branch-ai`. A command of that name from another source is not replaced
# without an explicit yes.
place_branch_command() {
  local link
  link="$(cmai_bin_dir)/${BRANCH_COMMAND}"

  if { [ -e "${link}" ] || [ -L "${link}" ]; } && ! [ "${link}" -ef "${BRANCH_COMMAND_SOURCE}" ] &&
    ! is_installer_command "${link}"; then
    echo
    warning "$(code "${link}")${C_YELLOW} already exists and was not written by this installer."
    if ! ask "Overwrite the existing command?" n; then
      echo "  ${C_YELLOW}${M_NOTE}Kept the existing command. To run the new one, use${C_RESET} $(code "$(to_tilde_path "${BRANCH_COMMAND_SOURCE}")")${C_YELLOW}.${C_RESET}"
      return 0
    fi
  fi
  if ! link_command "${BRANCH_COMMAND}" "${BRANCH_COMMAND_SOURCE}"; then
    warning "could not put $(code "${BRANCH_COMMAND}")${C_YELLOW} on the PATH."
    echo "  ${C_YELLOW}${M_NOTE}To run the command, use${C_RESET} $(code "$(to_tilde_path "${BRANCH_COMMAND_SOURCE}")")${C_YELLOW}.${C_RESET}"
    return 0
  fi
  hash -r
  if ! command -v "${BRANCH_COMMAND}" >/dev/null 2>&1; then
    warning "$(code "$(cmai_bin_dir)")${C_YELLOW} is not on your PATH, so git does not find $(code "git branch-ai")${C_YELLOW}."
  fi
}

step_branch_command() {
  local title

  if branch_command_is_current; then
    heading "Install the command $(code "git branch-ai")"
    echo
    echo "  $(code "$(to_tilde_path "${BRANCH_COMMAND_SOURCE}")") ${C_GREEN}is already up to date.${C_RESET}"
    return 0
  fi

  if [ -e "${BRANCH_COMMAND_SOURCE}" ]; then
    title="Update the command $(code "git branch-ai")"
  else
    title="Install the command $(code "git branch-ai")"
  fi
  if ! prompt_step "${title}"; then
    abort
  fi
  if ! write_script branch_command_content "${BRANCH_COMMAND_SOURCE}"; then
    die "failed to write $(code "${BRANCH_COMMAND_SOURCE}"). Aborting."
  fi
  place_branch_command
  echo "  ${C_GREEN}${M_OK}Done.${C_RESET}"
  echo
  echo "  Stage your changes, then run $(code "git branch-ai") to create a branch for them."
}

# The alias is a short name for the command. It names the script with its
# path, so it also works where git does not find the command on the PATH.
step_branch_alias() {
  local alias_name="${BRANCH_ALIAS}" input hint='' name value existing

  heading "Add a Git alias for $(code "git branch-ai")"
  echo
  if ! ask "Install a Git alias (e.g. git ${BRANCH_ALIAS})?" y; then
    echo "  ${C_YELLOW}${M_NOTE}Skipped.${C_RESET}"
    return 0
  fi

  while is_interactive; do
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
      prompt_label 'Alias name' ''
      IFS= read -r -e -i "${BRANCH_ALIAS}" input < /dev/tty || { printf '\n'; return 0; }
    else
      # Bash 3.2 shows the default as a hint instead of editable input.
      hint="[${BRANCH_ALIAS}]"
      prompt_label 'Alias name' "${hint}"
      IFS= read -r input < /dev/tty || { printf '\n'; return 0; }
    fi
    alias_name="${input:-${BRANCH_ALIAS}}"
    if [[ ! "${alias_name}" =~ ^[a-zA-Z][a-zA-Z0-9-]*$ ]]; then
      error 'Use a name that starts with a letter and contains only letters, numbers, or hyphens.'
    elif git --list-cmds=builtins,main,others | grep -Fx -- "${alias_name}" >/dev/null; then
      error "$(code "git ${alias_name}") is already a Git command. Choose another name."
    else
      prompt_answer 'Alias name' "${hint}" "$(code "${alias_name}")"
      break
    fi
  done

  name="alias.${alias_name}"
  value="!$(to_tilde_path "${BRANCH_COMMAND_SOURCE}")"
  if existing="$(git config --global --get "${name}")"; then
    if [ "${existing}" = "${value}" ]; then
      echo "  ${C_GREEN}${M_OK}The alias${C_RESET} $(code "git ${alias_name}") ${C_GREEN}is already set.${C_RESET}"
      return 0
    fi
    warning "$(code "${name}")${C_YELLOW} is already set to $(code "${existing}")${C_YELLOW}."
    echo
    if ! ask "Replace the existing alias?" n; then
      echo "  ${C_YELLOW}${M_NOTE}Kept the existing alias.${C_RESET}"
      return 0
    fi
  fi
  echo
  action "$(code "git config --global ${name} '${value}'")"
  # The alias is shell code. Keep Git Bash from converting it to a Windows path.
  if ! MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' git config --global "${name}" "${value}"; then
    die "failed to set $(code "${name}"). Aborting."
  fi
  echo "  ${C_GREEN}${M_OK}Done.${C_RESET}"
}

step_editor() {
  local editor kind config_path display_config_path
  local new_file_content=''

  editor="$(detect_editor)"
  kind="$(editor_kind "${editor}")"

  if [ "${kind}" = other ]; then
    heading "Check how your editor aborts a commit"
    echo
    echo "  ${C_YELLOW}${M_NOTE}Editor does not look like Vim (git uses${C_RESET} $(code "${editor:-no editor}")${C_YELLOW}).${C_RESET}"
    echo
    echo "  ${C_YELLOW}${M_NOTE}${C_BOLD}BE CAREFUL when using other editors:${C_RESET}"
    echo "  ${C_YELLOW}${M_NOTE}If you intend to abort the commit, first comment out the${C_RESET}"
    echo "  ${C_YELLOW}${M_NOTE}generated commit message, otherwise the commit WILL proceed.${C_RESET}"
    return 0
  fi

  if ! config_path="$(editor_config_path "${kind}")"; then
    heading "Abort commit on :q! (only for Vim users)"
    echo
    echo "  ${C_YELLOW}${M_NOTE}Neovim uses${C_RESET} $(code "init.lua")${C_YELLOW} here, so this script cannot add the snippet.${C_RESET}"
    echo "  ${C_YELLOW}${M_NOTE}To abort a commit on :q, add the snippet by hand, for example inside${C_RESET} $(code "vim.cmd([[ ... ]])")${C_YELLOW}:${C_RESET}"
    echo
    print_snippet "${VIM_SNIPPET}"
    return 0
  fi
  display_config_path="$(to_tilde_path "${config_path}")"

  heading "Append snippet to $(code "${display_config_path}") to abort commit on :q! (only for Vim users)"
  echo
  if [ -f "${config_path}" ] && grep -q 'augroup GitCommitAbort' "${config_path}"; then
    echo "  ${C_GREEN}${M_OK}Snippet is already present in${C_RESET} $(code "${config_path}")${C_GREEN}; no change needed.${C_RESET}"
    return 0
  fi

  if [ -f "${config_path}" ]; then
    echo "  Will append the following to $(code "${config_path}"):"
  else
    echo "  Will create $(code "${config_path}") with the following content:"
    if [ "${kind}" = vim ]; then
      new_file_content="${VIM_DEFAULTS_SNIPPET}"$'\n\n'
    fi
  fi
  echo
  print_snippet "${new_file_content}${VIM_SNIPPET}"
  echo
  echo "  ${C_YELLOW}${M_NOTE}${C_BOLD}INFO:${C_RESET}${C_YELLOW} This helps prevent accidentally committing a generated message.${C_RESET}"
  echo
  if ! ask "Run this step?" n; then
    echo "  ${C_YELLOW}${M_NOTE}Skipped.${C_RESET}"
    return 0
  fi
  echo

  if [ -f "${config_path}" ]; then
    action "Appending snippet to $(code "${config_path}")"
    # Start on a new line, also when the file does not end with one.
    if [ -n "$(tail -c 1 "${config_path}")" ]; then
      printf '\n' >> "${config_path}"
    fi
    printf '\n%s\n' "${VIM_SNIPPET}" >> "${config_path}"
  else
    action "Creating $(code "${config_path}")"
    mkdir -p "$(dirname "${config_path}")"
    printf '%s\n' "${new_file_content}${VIM_SNIPPET}" > "${config_path}"
  fi
  echo "  ${C_GREEN}${M_OK}Done.${C_RESET}"
}

step_manual() {
  heading "Manual action required"
  echo
  echo "  ${C_BOLD}Run $(code "git init")${C_BOLD} in each repository where you want this hook template to apply.${C_RESET}"
  echo
  echo "  $(code "git init") does not replace a hook that a repository already has."
  if links_hooks; then
    echo "  To link the hook in such a repository, run this command in the repository:"
    echo
    echo "  $(code "ln -sf $(to_tilde_path "${HOOK_SOURCE}") \"\$(git rev-parse --git-path hooks)/prepare-commit-msg\"")"
  else
    echo "  To update the hook of such a repository, run this command in the repository:"
    echo
    echo "  $(code "cp $(to_tilde_path "${hook_path}") \"\$(git rev-parse --git-path hooks)/\"")"
  fi
  echo
  echo "  To do this for all repositories in a directory that have a copy of the"
  echo "  hook from this installer, run the installer again with $(code "--repos DIR")."
  echo
}

main() {
  setup_colors
  parse_args "$@"
  detect_platform
  check_requirements
  banner
  trap cleanup EXIT

  select_features
  step_install_cmai
  step_api_key
  step_configure_cmai
  if [ "${feature_commit}" -eq 1 ]; then
    step_template_dir
    step_install_hook
    step_link_repos
    step_editor
  fi
  if [ "${feature_branch}" -eq 1 ]; then
    step_branch_command
    step_branch_alias
  fi
  if [ "${feature_commit}" -eq 1 ]; then
    step_manual
  fi
  outro
}

# Runs main, unless another script sources this file to use its functions.
if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  main "$@"
fi
