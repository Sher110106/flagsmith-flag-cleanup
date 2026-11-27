# Decide, per flag, whether its code can go.
# Input: {envs: [{name, features, states}], tags, refs: {flag: [loc]}, default_refs: {flag: n},
#         running: [featureId], pending: [featureId], minAge}
# Output: one evidence object per flag. First matching rule wins; any doubt means keep.

def epoch:
  if . == null then null
  else sub("\\.[0-9]+"; "") | sub("(Z|[+-]00:?00)$"; "") | strptime("%Y-%m-%dT%H:%M:%S") | mktime
  end;
def state: if . then "on" else "off" end;
def where(f): map(select(f) | .env) | join(", ");

.minAge as $minAge
| (.tags | map(select(.permanent) | .id)) as $perm
| (.tags | map(select(.stale) | .id)) as $staleTags
| .refs as $refs
| (.default_refs // {}) as $defaultRefs
| (.running // []) as $running
| (.pending // []) as $pending
| [.envs[] | {name, f: (.features | INDEX(.id)), s: (.states | INDEX(.f))}] as $envs
| [
    .envs[0].features[] as $feat
    | ($feat.id | tostring) as $k
    | [ $envs[]
        | .f[$k] as $x | .s[$k] as $st
        | {env: .name, on: $x.on, value: $x.value, seg: $x.seg, ids: ($x.ids // 0),
           split: ($st.split // false), updated: $st.updated, complete: ($x != null and $st != null)} ] as $per
    | ([$per[].updated, $feat.changed, $feat.created] | map(epoch) | map(select(. != null)) | max) as $last
    | (if $last then ((now - $last) / 86400 | floor) else null end) as $age
    | ($refs[$feat.name] // []) as $locs
    | ($defaultRefs[$feat.name] // 0) as $onDefault
    | ($per | map(.on) | unique) as $ons
    | ($per | map(.value) | unique) as $vals
    | ($feat.tags // []) as $tags
    | {name: $feat.name, id: $feat.id, archived: $feat.archived, age: $age,
       stale_tag: any($tags[]; IN($staleTags[])), refs: ($locs | length), locs: $locs, envs: $per}
    + if $feat.archived and ($locs | length) == 0 and $onDefault == 0 then {verdict: "done"}
      elif any($per[]; .complete | not) then {verdict: "keep", why: "no state recorded in \($per | where(.complete | not))"}
      elif any($per[]; (.on | type) != "boolean" or (.seg | type) != "number") then
        {verdict: "keep", why: "incomplete data in \($per | where((.on | type) != "boolean" or (.seg | type) != "number"))"}
      elif any($tags[]; IN($perm[])) then {verdict: "keep", why: "permanent tag"}
      elif any($running[]; . == $feat.id) then {verdict: "keep", why: "experiment not completed"}
      elif any($pending[]; . == $feat.id) then {verdict: "keep", why: "change request pending"}
      elif any($per[]; .seg > 0) then {verdict: "keep", why: "segment override in \($per | where(.seg > 0))"}
      elif any($per[]; .ids > 0) then {verdict: "keep", why: "identity override in \($per | where(.ids > 0))"}
      elif any($per[]; .ids < 0) then {verdict: "keep", why: "identity override count incomplete in \($per | where(.ids < 0))"}
      elif any($per[]; .split) then {verdict: "keep", why: "variant weights set in \($per | where(.split))"}
      elif ($ons | length) > 1 then {verdict: "keep", why: "on in \($per | where(.on)); off in \($per | where(.on | not))"}
      elif ($vals | length) > 1 then {verdict: "keep", why: "value differs across environments"}
      elif $age == null then {verdict: "keep", why: "last change unknown"}
      elif $age < $minAge then {verdict: "keep", why: "changed \($age)d ago (min-age \($minAge)d)"}
      elif ($locs | length) == 0 and $onDefault > 0 then
        {verdict: "keep", why: "still read on the default branch; archive after the cleanup PR merges"}
      elif ($locs | length) == 0 then
        {verdict: "archive", keep: ($ons[0] | state), value: $vals[0], why: "not referenced in code"}
      else
        {verdict: "remove", keep: ($ons[0] | state), value: $vals[0],
         why: "\($ons[0] | state) in all \($per | length) envs, unchanged \($age)d\(if $feat.archived then "; already archived" else "" end)"}
      end
  ]
| map(select(.verdict != "done"))
