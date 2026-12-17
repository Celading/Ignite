#!/usr/bin/env bash

hq0856_thread_owner() {
  local role="$1"
  case "${role}" in
    gc-*|schmon|schd-worker) printf '%s\n' 'cangjie-runtime' ;;
    DispatchQueue_1:*main-thread*) printf '%s\n' 'application-main' ;;
    *) printf '%s\n' 'unknown' ;;
  esac
}

hq0856_normalize_darwin_thread_sample() {
  local raw="$1"
  local phase="$2"
  local output="$3"
  awk -v phase="${phase}" '
    BEGIN {
      OFS="\t"
      print "phase", "thread_id", "state", "role", "owner"
    }
    function owner(role) {
      if (role ~ /^gc-/ || role == "schmon" || role == "schd-worker") {
        return "cangjie-runtime"
      }
      if (role ~ /^DispatchQueue_1: com[.]apple[.]main-thread/) {
        return "application-main"
      }
      return "unknown"
    }
    /^[[:space:]]*[0-9]+[[:space:]]+Thread_[0-9]+/ {
      line=$0
      sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", line)
      identity=line
      sub(/[ :].*$/, "", identity)
      role=line
      if (role ~ /^Thread_[0-9]+:/) {
        sub(/^Thread_[0-9]+:[[:space:]]*/, "", role)
      } else {
        sub(/^Thread_[0-9]+[[:space:]]+/, "", role)
      }
      sub(/[[:space:]]+[(]serial[)][[:space:]]*$/, "", role)
      print phase, identity, "sampled", role, owner(role)
    }
  ' "${raw}" >"${output}"
  [[ "$(awk 'END { print NR + 0 }' "${output}")" -gt 1 ]]
}

hq0856_capture_thread_identity_snapshot() {
  local pid="$1"
  local phase="$2"
  local output_dir="$3"
  local os_name
  local raw="${output_dir}/thread-identity-${phase}.raw.txt"
  local normalized="${output_dir}/thread-identity-${phase}.tsv"
  os_name="$(uname -s 2>/dev/null || true)"

  case "${os_name}" in
    Darwin)
      command -v sample >/dev/null 2>&1 || return 67
      sample "${pid}" 1 10 -file "${raw}" >/dev/null 2>&1 || return 67
      hq0856_normalize_darwin_thread_sample "${raw}" "${phase}" "${normalized}" || return 68
      ;;
    Linux)
      [[ -d "/proc/${pid}/task" ]] || return 67
      printf 'phase\tthread_id\tstate\trole\towner\n' >"${normalized}"
      local task tid state role owner
      for task in "/proc/${pid}/task/"*; do
        [[ -d "${task}" ]] || continue
        tid="${task##*/}"
        role="$(tr -d '\n' <"${task}/comm" 2>/dev/null || true)"
        state="$(awk '{ print $3 }' "${task}/stat" 2>/dev/null || true)"
        owner="$(hq0856_thread_owner "${role}")"
        [[ -n "${role}" && -n "${state}" ]] || return 68
        printf '%s\t%s\t%s\t%s\t%s\n' "${phase}" "${tid}" "${state}" "${role}" "${owner}" >>"${normalized}"
      done
      [[ "$(awk 'END { print NR + 0 }' "${normalized}")" -gt 1 ]] || return 68
      ;;
    *)
      return 67
      ;;
  esac

  awk 'END { print NR - 1 }' "${normalized}"
}

hq0856_diff_thread_identity_snapshots() {
  local from_phase="$1"
  local to_phase="$2"
  local before="$3"
  local after="$4"
  local output="$5"
  awk -F '\t' -v from_phase="${from_phase}" -v to_phase="${to_phase}" '
    BEGIN {
      OFS="\t"
      print "from_phase", "to_phase", "change", "thread_id", "state", "role", "owner"
    }
    NR == FNR {
      if (FNR > 1) {
        before[$2]=$3 OFS $4 OFS $5
      }
      next
    }
    FNR > 1 {
      after_seen[$2]=1
      if (!($2 in before)) {
        print from_phase, to_phase, "added", $2, $3, $4, $5
      }
    }
    END {
      for (identity in before) {
        if (!(identity in after_seen)) {
          split(before[identity], fields, OFS)
          print from_phase, to_phase, "removed", identity, fields[1], fields[2], fields[3]
        }
      }
    }
  ' "${before}" "${after}" >"${output}"
}
