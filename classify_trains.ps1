<#
  从 cache/rt_*.json 里读 train_style / jiaolu_train_style，
  给 data.json 的每趟车补上 type（复兴号/和谐号/绿皮）和 model。
#>
param(
  [string]$Date = '20261208'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$cache = Join-Path $root 'cache'
$dataPath = Join-Path $root 'data.json'

function Save-Utf8([string]$path, [string]$text) {
  [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-TrainType([string]$code, [string]$style) {
  $s = ($style -replace '_.*$', '').Trim().ToUpper()
  if ($s -match '^CRH') { return '和谐号' }
  if ($s -match '^CR[0-9]' -or $s -match '^CR[A-Z]') { return '复兴号' }
  if ($s -match '^25[GKTZ]' -or $s -match '^22' -or $s -match '^19') { return '绿皮' }
  if ($code -match '^[GC]') { return '复兴号' }
  if ($code -match '^D') { return '和谐号' }
  return '绿皮'
}

$data = Get-Content $dataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$counts = @{}

foreach ($t in $data.trains) {
  $code = [string]$t.code
  $f = Get-ChildItem $cache -Filter "rt_${code}_*.json" | Select-Object -First 1
  $style = ''
  if ($f) {
    try {
      $j = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
      $s = @($j.data.trainDetail.stopTime)[0]
      $style = [string]$s.train_style
      if ([string]::IsNullOrWhiteSpace($style)) { $style = [string]$s.jiaolu_train_style }
    } catch { }
  }

  $model = ($style -replace '_.*$', '').Trim()
  $model = $model -replace 'DC600V', ''
  if ([string]::IsNullOrWhiteSpace($model)) { $model = $code.Substring(0,1) + ' 系列' }

  $type = Get-TrainType $code $style

  $t | Add-Member -NotePropertyName type -NotePropertyValue $type -Force
  $t | Add-Member -NotePropertyName model -NotePropertyValue $model -Force

  if (-not $counts.ContainsKey($type)) { $counts[$type] = 0 }
  $counts[$type]++
}

$json = $data | ConvertTo-Json -Depth 10 -Compress
Save-Utf8 $dataPath $json
Save-Utf8 (Join-Path $root 'data.js') ("window.TRAIN_DATA = " + $json + ";")

$counts.GetEnumerator() | ForEach-Object { "$($_.Key): $($_.Value)" }
Write-Host "已写入 data.js/data.json"
