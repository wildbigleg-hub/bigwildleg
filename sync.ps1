<#
.SYNOPSIS
    扫描 Axure 导出目录，把有变化的原型一次性同步到 GitHub

.DESCRIPTION
    约定：每个项目导出到 <SourceRoot>\<项目名>\，该目录里必须有 index.html。

    - 第一次遇到的项目会询问「公司代码 / 项目拼音目录名 / 首页显示名」，
      结果记录在仓库的 sync.json 里，以后不再问。
    - 内容没变化的项目自动跳过（按文件内容哈希比对），不会产生空提交。
    - 全部处理完后统一提交、推送一次。

.EXAMPLE
    .\sync.ps1

.EXAMPLE
    .\sync.ps1 -Force
    忽略内容比对，所有项目重新发布。
#>
[CmdletBinding()]
param(
    [string]$SourceRoot = 'C:\Users\yang.tao\Documents\Axure\publish',
    [string]$Company = 'MTH',
    [switch]$Force,
    [switch]$NoPush
)

$ErrorActionPreference = 'Stop'
$DefaultCompany = $Company
$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$SyncFile = Join-Path $RepoRoot 'sync.json'
$PublishScript = Join-Path $RepoRoot 'publish.ps1'

function Write-Utf8NoBom {
    param([string]$Path, [string]$Content)
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-FolderHash {
    param([string]$Path)
    $rootPath = (Resolve-Path -LiteralPath $Path).Path
    $files = @(Get-ChildItem -LiteralPath $rootPath -Recurse -File | Sort-Object FullName)
    $sb = New-Object System.Text.StringBuilder
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($rootPath.Length).TrimStart('\')
        [void]$sb.Append($rel).Append('|').Append($f.Length).Append('|')
        [void]$sb.Append((Get-FileHash -LiteralPath $f.FullName -Algorithm SHA1).Hash).Append("`n")
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLower()
    }
    finally {
        $sha.Dispose()
    }
}

function Write-ChangedLinks {
    param($Projects)
    $Projects = @($Projects)
    if ($Projects.Count -eq 0) { return }

    Write-Host ""
    Write-Host "================ 本次更新的原型链接 ================" -ForegroundColor Cyan
    foreach ($p in $Projects) {
        Write-Host ""
        Write-Host ("[$($p.Company)] $($p.Title)")
        Write-Host ("https://wildbigleg-hub.github.io/bigwildleg/$($p.Company)/$($p.Project)/") -ForegroundColor Green
    }
    Write-Host ""
    Write-Host "本次更新 $($Projects.Count) 个原型" -ForegroundColor DarkGray
}

# ---------- 读取映射配置 ----------

$cfg = @{ projects = @{} }
if (Test-Path $SyncFile) {
    try {
        $json = Get-Content $SyncFile -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        throw "sync.json 格式有问题：$($_.Exception.Message)"
    }
    if ($json.projects) {
        foreach ($p in $json.projects.PSObject.Properties) {
            $cfg.projects[$p.Name] = @{
                company       = [string]$p.Value.company
                project       = [string]$p.Value.project
                title         = [string]$p.Value.title
                lastHash      = [string]$p.Value.lastHash
                lastPublished = [string]$p.Value.lastPublished
            }
        }
    }
}

function Save-Config {
    $projects = [ordered]@{}
    foreach ($k in ($cfg.projects.Keys | Sort-Object)) {
        $v = $cfg.projects[$k]
        $projects[$k] = [ordered]@{
            company       = $v.company
            project       = $v.project
            title         = $v.title
            lastHash      = $v.lastHash
            lastPublished = $v.lastPublished
        }
    }
    $obj = [ordered]@{ projects = $projects }
    Write-Utf8NoBom -Path $SyncFile -Content ($obj | ConvertTo-Json -Depth 6)
}

# ---------- 前置检查 ----------

if (-not (Test-Path $SourceRoot)) {
    throw "导出目录不存在：$SourceRoot"
}
if (-not (Test-Path $PublishScript)) {
    throw "找不到 publish.ps1：$PublishScript"
}

$rootHtmls = @(Get-ChildItem $SourceRoot -File | Where-Object { $_.Extension -in @('.html', '.htm') })
$rootHasExport = (Test-Path (Join-Path $SourceRoot 'index.html')) -or ($rootHtmls.Count -ge 1)

# 兼容：直接导出到了根目录时，先归位到子文件夹
if ($rootHasExport) {
    Write-Host ""
    Write-Host "根目录里有直接导出的原型，没有放进项目子文件夹。" -ForegroundColor Yellow
    $otherProjects = @(Get-ChildItem $SourceRoot -Directory | Where-Object {
        (Test-Path (Join-Path $_.FullName 'index.html')) -or
        (@(Get-ChildItem $_.FullName -File | Where-Object { $_.Extension -in @('.html', '.htm') }).Count -eq 1)
    })
    if ($otherProjects.Count -gt 0) {
        Write-Host "注意：根目录已有当前这份导出，子文件夹里还放着其他项目，别搞混了。" -ForegroundColor Yellow
    }
    $name = Read-Host "输入这份原型对应的项目文件夹名，脚本会把它移进去（直接回车跳过）"
    if (-not [string]::IsNullOrWhiteSpace($name)) {
        $name = $name.Trim() -replace '[\\/:*?"<>|]', ''
        if ([string]::IsNullOrWhiteSpace($name)) { throw "项目文件夹名不合法。" }
        $dest = Join-Path $SourceRoot $name
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        $items = @(Get-ChildItem -LiteralPath $SourceRoot -Force | Where-Object {
            $_.FullName -ne $dest -and $_.Extension -notin @('.bat', '.cmd', '.ps1', '.lnk')
        })
        foreach ($i in $items) {
            Move-Item -LiteralPath $i.FullName -Destination $dest -Force
        }
        Write-Host "已归位到：$dest" -ForegroundColor Green
    }
}

# ---------- 扫描项目 ----------

$dirs = @(Get-ChildItem $SourceRoot -Directory |
    Where-Object {
        (Test-Path (Join-Path $_.FullName 'index.html')) -or
        (@(Get-ChildItem $_.FullName -File | Where-Object { $_.Extension -in @('.html', '.htm') }).Count -eq 1)
    } |
    Sort-Object Name)

if ($dirs.Count -eq 0) {
    Write-Host "在 $SourceRoot 下没有找到可用的项目子文件夹。" -ForegroundColor Yellow
    Write-Host "每个项目要放进 publish\<项目名>\，里面是 index.html（或唯一的 html 文件）。"
    return
}

Write-Host ""
Write-Host "发现 $($dirs.Count) 个项目目录：$((($dirs | ForEach-Object { $_.Name }) -join '、'))" -ForegroundColor Cyan
Write-Host ""

$updated = 0
$skipped = 0
$failed = @()
$updatedProjects = @()

# 当前已发布的显示名，用来判断 sync.json 里的 title 是否被改过
$deployedTitles = @{}
$metaPath = Join-Path $RepoRoot 'projects.json'
if (Test-Path $metaPath) {
    try {
        $metaJson = Get-Content $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $metaJson.projects) {
            $deployedTitles["$($p.company)/$($p.project)"] = [string]$p.title
        }
    }
    catch { }
}

foreach ($d in $dirs) {
    $name = $d.Name
    Write-Host "=== $name ==="

    if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
        Write-Host "文件夹名只能用英文、数字、- 和 _，请重命名后再同步。" -ForegroundColor Red
        $failed += $name
        continue
    }

    # 新项目不再询问：公司默认 MTH，GitHub 目录名直接用子文件夹名
    if (-not $cfg.projects.ContainsKey($name)) {
        $cfg.projects[$name] = @{
            company       = $DefaultCompany
            project       = $name
            title         = $name
            lastHash      = ''
            lastPublished = ''
        }
        Write-Host "新项目：$DefaultCompany/$name（首页显示名同目录名）" -ForegroundColor Cyan
        Save-Config
    }

    $entry = $cfg.projects[$name]
    $hash = Get-FolderHash -Path $d.FullName
    $key = "$($entry.company)/$($entry.project)"
    $titleChanged = ($deployedTitles[$key] -ne $entry.title)

    if (-not $Force -and -not $titleChanged -and $entry.lastHash -eq $hash) {
        Write-Host "内容没有变化，跳过。" -ForegroundColor DarkGray
        $skipped++
        continue
    }
    if ($titleChanged -and $entry.lastHash -eq $hash) {
        Write-Host "显示名有调整，重新生成首页信息。" -ForegroundColor DarkGray
    }

    Write-Host "发布到 $($entry.company)/$($entry.project) ..." -ForegroundColor DarkGray
    & powershell -NoProfile -ExecutionPolicy Bypass -File $PublishScript `
        -Company $entry.company -Project $entry.project `
        -Source $d.FullName -ProjectName $entry.title `
        -NoCommit -NoPush

    if ($LASTEXITCODE -ne 0) {
        Write-Host "发布失败，已跳过。" -ForegroundColor Red
        $failed += $name
        continue
    }

    $entry.lastHash = $hash
    $entry.lastPublished = Get-Date -Format 'yyyy-MM-dd'
    Save-Config
    $updated++
    $updatedProjects += [pscustomobject]@{
        Company = $entry.company
        Project = $entry.project
        Title   = $entry.title
    }
}

# ---------- 统一提交推送 ----------

Write-Host ""
Push-Location $RepoRoot
try {
    $dirty = @(git status --porcelain)
    if ($dirty.Count -eq 0) {
        Write-Host "本次没有内容变化，不需要提交。" -ForegroundColor DarkGray
    }
    else {
        $msg = "sync: 原型快照 " + (Get-Date -Format 'yyyy-MM-dd HH:mm')
        git add -A

        # 只保留一条提交：每次同步都改写同一个快照，旧版本不堆进历史
        $count = @(git rev-list HEAD).Count
        if ($count -eq 0) {
            git commit -m $msg | Out-Null
        }
        else {
            if ($count -gt 1) {
                $root = @(git rev-list --max-parents=0 HEAD) | Select-Object -Last 1
                git reset --soft $root | Out-Null
            }
            git commit --amend -m $msg | Out-Null
        }

        if ($LASTEXITCODE -ne 0) {
            Write-Host "提交失败，请检查 git 状态。" -ForegroundColor Red
        }
        else {
            $short = (git rev-parse --short HEAD)
            Write-Host "已生成快照提交 $short（历史保持 1 条）" -ForegroundColor DarkGray
            if ($NoPush) {
                Write-Host "已提交，跳过推送（-NoPush）。" -ForegroundColor Yellow
            }
            else {
                $remotes = @(git remote)
                if ($remotes.Count -eq 0) {
                    Write-Host "还没配置远程仓库。" -ForegroundColor Yellow
                }
                else {
                    git push --force-with-lease
                    if ($LASTEXITCODE -eq 0) {
                        Write-Host "已推送到 GitHub，约 1 分钟后线上生效。" -ForegroundColor Green
                        Write-Host "如果打开还是旧页面，按 Ctrl+F5 强制刷新（Pages 缓存约 10 分钟）。" -ForegroundColor DarkGray
                    }
                    else {
                        Write-Host "推送失败：远程仓库可能有网页端或其他电脑的改动，先执行 git fetch 再看，别直接强推。" -ForegroundColor Red
                    }
                }
            }

            # 清掉本地旧对象，避免 .git 越来越大
            git reflog expire --expire=now --all | Out-Null
            git gc --prune=now --quiet | Out-Null
            $size = (git count-objects -vH | Select-String '^size-pack:' | ForEach-Object { ($_ -split ':', 2)[1].Trim() })
            if ($size) { Write-Host "本地仓库体积：$size" -ForegroundColor DarkGray }
        }
    }
}
finally {
    Pop-Location
}

# ---------- 结果汇总 ----------

Write-Host ""
Write-Host "完成：更新 $updated 个，跳过 $skipped 个$(if ($failed.Count) { "，失败 $($failed.Count) 个（$($failed -join '、')）" })" -ForegroundColor Green
Write-ChangedLinks -Projects $updatedProjects
