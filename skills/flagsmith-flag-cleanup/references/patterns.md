# Flag reads by SDK, and what each becomes

Replace the read with the scan's state (`true` for KEEP on, `false` for off) or VALUE, then simplify until no constant condition is left. Value reads return the flag's value whether the flag is on or off, so inline VALUE in both cases.

## Simplifying after the swap

| Before (flag on) | After |
|---|---|
| `if (true) { A } else { B }` | `A` |
| `cond ? A : B` with cond `true` | `A` |
| `if (!enabled) return X;` | delete the guard |
| `enabled && doThing()` | `doThing()` |
| `value ?? fallback` | the literal; delete `fallback` if nothing else uses it |

Mirror each row for a flag that is off: keep `B`, and code after `if (!enabled) return X;` becomes dead, so the function returns `X`.

When a function, class, file or import is left with no callers, delete it too. Search for its name before deleting.

## JavaScript and TypeScript (`flagsmith`, `@flagsmith/flagsmith`, `@flagsmith/nodejs`)

- `flagsmith.hasFeature('f')`, `flags.isFeatureEnabled('f')`, `flags.getFlag('f').enabled` → state.
- `flagsmith.getValue('f')`, `flags.getFeatureValue('f')`, `flags.getFlag('f').value` → VALUE.
- `getValue('f', { json: true })` → the parsed literal object.
- React: `const { f } = useFlags(['f'])` → drop `'f'` from the array and the destructure; delete the hook call when the array is empty. `f.enabled` → state, `f.value` → VALUE.
- `getExperimentFlag('f')` / `useExperiment('f')` read a finished experiment: inline VALUE and delete the exposure and conversion tracking that only existed for the experiment, after asking the user.

## Python (`flagsmith`)

- `flags.is_feature_enabled("f")` → `True` / `False`.
- `flags.get_feature_value("f")` → VALUE as a Python literal (`None`, not `null`).
- `flags.get_flag("f").enabled` / `.value` → same.

## Go (`flagsmith-go-client`)

- `enabled, err := flags.IsFeatureEnabled("f")` → delete both the call and its `if err != nil` block; use the constant directly.
- `v, err := flags.GetFeatureValue("f")` → the literal, typed for its use (`v.(string)` casts go too).

## Java and Kotlin

- `flags.isFeatureEnabled("f")` → `true` / `false`; `flags.getFeatureValue("f")` → VALUE with the cast removed.

## Ruby, PHP, .NET

- `flags.is_feature_enabled('f')`, `$flags->isFeatureEnabled('f')`, `await flags.IsFeatureEnabled("f")` → state.
- `get_feature_value`, `getFeatureValue`, `GetFeatureValue` → VALUE.

## Places a flag name hides

- Constants and enums of flag names: delete the entry once its uses are gone.
- Test doubles and fixtures: entries such as `{ f: true }` in a fake flags object.
- Bootstrap or default-flag files (`flagsmith eval --js` output, `defaultFlags`, offline JSON): delete the flag's entry.
- Docs and changelogs: leave history alone; update docs that describe the flag as current.
