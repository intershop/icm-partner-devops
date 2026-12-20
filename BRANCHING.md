# Git Branching & Release Strategy

## Branches

- `main` – Main development branch. All new features and bug fixes are developed and merged here.
- `stable/*` – Stable release branches. Only tested and approved changes are merged here.

## Regular Development

1. Develop new features and bug fixes in feature branches based on `main`.
2. Merge completed features and fixes into `main` via Pull Requests.
3. Test changes before release.
4. Merge `main` into the respective `stable/*` branch when preparing a release.
5. Tag the release with a version number.

## Hotfixes

1. Create a hotfix branch from the affected `stable/*` branch.
2. Apply and test the fix.
3. Merge the hotfix into the stable branch.
4. Cherry-pick or merge the hotfix into `main` to keep both branches in sync.
5. Create a patch release if required.

**Important:** Every feature and bug fix intended for `main` must be merged into `main`. Every hotfix applied to a stable branch must also be integrated into `main` to prevent the branches from diverging.