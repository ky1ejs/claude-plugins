# diff-lines.awk — parse a unified diff (git/gh format).
#
# Two modes, selected via -v MODE=...:
#   commentable : emit one "path<TAB>side<TAB>line<TAB>hunk" row per line that GitHub will
#                 accept an inline review comment on. Used to validate/filter
#                 findings before posting so the reviews API doesn't 422 on a bad
#                 anchor (it rejects the ENTIRE review if any one comment is off).
#                 hunk numbers the diff's hunks from 1, so a multi-line range
#                 can be checked to start and end in the same hunk.
#   annotate    : re-emit the diff with an "old new" line-number gutter so the
#                 reviewer can read exact line numbers to anchor comments to.
#
# Portable: uses only POSIX awk features (no gawk 3-arg match / gensym).

BEGIN { newpath=""; oldpath=""; newLine=0; oldLine=0; inhunk=0; hunk=0; oldLeft=0; newLeft=0 }

# git C-quotes a path with a quote, backslash, control or non-ASCII byte
# ("a/caf\303\251.txt"), and puts a tab after a path that holds a space.
# Run under LC_ALL=C so an octal escape becomes the one byte it names.
function path_of(p, prefix,   out, i, c, n, k) {
  sub(/\t$/, "", p)
  if (substr(p, 1, 1) == "\"" && substr(p, length(p), 1) == "\"") {
    p = substr(p, 2, length(p) - 2); out = ""
    for (i = 1; i <= length(p); i++) {
      c = substr(p, i, 1)
      if (c != "\\") { out = out c; continue }
      i++; c = substr(p, i, 1)
      if (c ~ /[0-7]/) {
        n = 0
        for (k = 0; k < 3 && substr(p, i + k, 1) ~ /[0-7]/; k++) n = n * 8 + substr(p, i + k, 1)
        i += k - 1; out = out sprintf("%c", n)
      } else if (c == "n") out = out "\n"
      else if (c == "t") out = out "\t"
      else if (c == "a") out = out "\007"
      else if (c == "b") out = out "\010"
      else if (c == "f") out = out "\014"
      else if (c == "r") out = out "\r"
      else if (c == "v") out = out "\013"
      else out = out c
    }
    p = out
  }
  if (p == "/dev/null") return ""
  if (substr(p, 1, length(prefix)) == prefix) p = substr(p, length(prefix) + 1)
  return p
}

{
  line = $0

  # Inside a hunk, its header's line counts say how many lines belong to it,
  # so a removed "-- x" or added "++ x" line is content, not a file header.
  if (inhunk && (oldLeft > 0 || newLeft > 0)) {
    c = substr(line, 1, 1)
    rest = substr(line, 2)
    if (c == "+") {                                 # addition: RIGHT side only
      if (MODE=="commentable") { if (newpath!="") emit(newpath,"RIGHT",newLine) }
      else annot("",newLine,"+",rest)
      newLine++; newLeft--
    } else if (c == "-") {                          # deletion: LEFT side only
      if (MODE=="commentable") { if (oldpath!="") emit(oldpath,"LEFT",oldLine) }
      else annot(oldLine,"","-",rest)
      oldLine++; oldLeft--
    } else if (c == " " || line == "") {            # context: both sides
      if (MODE=="commentable") { if (newpath!="") emit(newpath,"RIGHT",newLine) }
      else annot(oldLine,newLine," ",rest)
      newLine++; oldLine++; newLeft--; oldLeft--
    } else if (c == "\\") {                         # "\ No newline at end of file"
      if (MODE=="annotate") printf "            %s\n", line
    } else {
      inhunk=0                                      # anything else ends the hunk
    }
    if (inhunk) next
  }
  if (inhunk && substr(line, 1, 1) == "\\") {     # "\ No newline" after the last line
    if (MODE=="annotate") printf "            %s\n", line
    next
  }
  inhunk=0

  # File headers. Capture both old (LEFT) and new (RIGHT) paths.
  if (line ~ /^diff --git /) { if (MODE=="annotate") print line; next }
  if (line ~ /^--- /) {
    p=line; sub(/^--- /,"",p); oldpath=path_of(p, "a/")
    if (MODE=="annotate") print line
    next
  }
  if (line ~ /^\+\+\+ /) {
    p=line; sub(/^\+\+\+ /,"",p); newpath=path_of(p, "b/")
    if (MODE=="annotate") print line
    next
  }

  # Hunk header: @@ -oldStart[,oldCount] +newStart[,newCount] @@ [heading]
  if (line ~ /^@@ /) {
    old=$2; new=$3
    sub(/^-/,"",old); sub(/^\+/,"",new)
    n2=split(new,na,","); newLine=na[1]+0; newLeft=(n2>1 ? na[2]+0 : 1)
    n1=split(old,oa,","); oldLine=oa[1]+0; oldLeft=(n1>1 ? oa[2]+0 : 1)
    inhunk=1; hunk++
    if (MODE=="annotate") printf "            %s\n", line
    next
  }
}

function emit(path,side,ln) { printf "%s\t%s\t%d\t%d\n", path, side, ln, hunk }
function annot(o,n,sym,txt) { printf "%5s %5s %s%s\n", o, n, sym, txt }
