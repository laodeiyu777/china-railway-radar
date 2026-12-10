<#
  全国版数据抓取（精简样本）：
  1) 抓 26 个枢纽站的车站大屏
  2) 每个枢纽取距离最长的若干车次
  3) 逐车次抓完整经停站 + GCJ-02 坐标
  4) 生成 data.js / data.json，并下载中国地图 GeoJSON -> china.js
#>
param(
  [string]$Date = '20261208',
  [int]$PerHub = 8,
  [int]$MaxTrains = 140,
  [int]$DelayMs = 350
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$cache = Join-Path $root 'cache'
New-Item -ItemType Directory -Force -Path $cache | Out-Null

function Save-Utf8([string]$path, [string]$text) {
  [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

function To-Min([string]$t) {
  if ($t -match '^(\d{1,2}):?(\d{2})$') { return ([int]$matches[1] * 60 + [int]$matches[2]) }
  return $null
}

$wxHeaders = @{
  'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36 MicroMessenger/8.0.40'
  'Referer'    = 'https://servicewechat.com/'
  'Origin'     = 'https://servicewechat.com'
}

$hubs = @(
  @{ code='VNP'; name='北京南' },
  @{ code='AOH'; name='上海虹桥' },
  @{ code='IZQ'; name='广州南' },
  @{ code='IOQ'; name='深圳北' },
  @{ code='ICW'; name='成都东' },
  @{ code='CUW'; name='重庆北' },
  @{ code='WHN'; name='武汉' },
  @{ code='EAY'; name='西安北' },
  @{ code='ZAF'; name='郑州东' },
  @{ code='HGH'; name='杭州东' },
  @{ code='NKH'; name='南京南' },
  @{ code='CWQ'; name='长沙南' },
  @{ code='TJP'; name='天津' },
  @{ code='JGK'; name='济南西' },
  @{ code='UUH'; name='徐州东' },
  @{ code='ENH'; name='合肥南' },
  @{ code='NXG'; name='南昌西' },
  @{ code='FZS'; name='福州' },
  @{ code='XKS'; name='厦门北' },
  @{ code='KOM'; name='昆明南' },
  @{ code='KQW'; name='贵阳北' },
  @{ code='LAJ'; name='兰州西' },
  @{ code='VAB'; name='哈尔滨西' },
  @{ code='SBT'; name='沈阳北' },
  @{ code='QHK'; name='青岛北' },
  @{ code='NFZ'; name='南宁东' }
)

function Get-Board([string]$code, [string]$date) {
  $path = Join-Path $cache "board_${code}_${date}.json"
  if (Test-Path $path) {
    return (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json)
  }
  $body = "train_start_date=$date&train_station_code=$code"
  $r = Invoke-WebRequest -Uri 'https://mobile.12306.cn/wxxcx/wechat/bigScreen/queryTrainByStation' -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded' -Headers $wxHeaders -UseBasicParsing -TimeoutSec 40
  $c = if ($r.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($r.Content) } else { [string]$r.Content }
  Save-Utf8 $path $c
  return ($c | ConvertFrom-Json)
}

function Get-Runtime([string]$code, [string]$date) {
  $path = Join-Path $cache "rt_${code}_${date}.json"
  if (Test-Path $path) { return (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json) }

  $body = "trainCode=$code&startDay=$date"
  $success = $false
  $lastErr = ''
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    try {
      $r = Invoke-WebRequest -Uri 'https://mobile.12306.cn/wxxcx/wechat/main/travelServiceQrcodeTrainInfo' -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded' -Headers $wxHeaders -UseBasicParsing -TimeoutSec 40
      $c = if ($r.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($r.Content) } else { [string]$r.Content }
      $j = $c | ConvertFrom-Json
      if ($j.data -and $j.data.trainDetail -and @($j.data.trainDetail.stopTime).Count -ge 3) {
        Save-Utf8 $path $c
        return $j
      }
      $lastErr = "empty"
    } catch {
      $lastErr = $_.Exception.Message
    }
    Start-Sleep -Seconds 2
  }
  throw "runtime failed: $lastErr"
}

# 1. boards
$boards = @{}
foreach ($hub in $hubs) {
  try {
    Write-Host "board $($hub.code) $($hub.name)" -ForegroundColor DarkGray
    $boards[$hub.code] = Get-Board $hub.code $Date
  } catch {
    Write-Warning "board $($hub.code) failed: $($_.Exception.Message)"
  }
  Start-Sleep -Milliseconds 300
}

# 2. candidates: per-hub longest-distance trains
$candMap = @{}
foreach ($hub in $hubs) {
  if (-not $boards.ContainsKey($hub.code)) { continue }
  $items = @($boards[$hub.code].data)
  $items = $items | Where-Object { $_.station_train_code -and $_.start_station_name -and $_.end_station_name }
  $items = $items | Sort-Object { $v = 0.0; [void][double]::TryParse([string]$_.distance, [ref]$v); $v } -Descending | Select-Object -First $PerHub
  foreach ($it in $items) {
    $code = [string]$it.station_train_code
    if (-not $candMap.ContainsKey($code)) { $candMap[$code] = $it }
  }
}
$candidates = @($candMap.Values | Sort-Object { $v = 0.0; [void][double]::TryParse([string]$_.distance, [ref]$v); $v } -Descending | Select-Object -First $MaxTrains)
Write-Host "候选车次: $($candidates.Count)" -ForegroundColor Green

# 3. runtime
$trains = New-Object System.Collections.ArrayList
$stations = @{}
$ok = 0
$fail = 0

foreach ($c in $candidates) {
  $code = [string]$c.station_train_code
  try {
    $j = Get-Runtime $code $Date
    $rawStops = @($j.data.trainDetail.stopTime)
    $stops = New-Object System.Collections.ArrayList

    foreach ($s in $rawStops) {
      $name = [string]$s.stationName
      $lat = 0.0; $lon = 0.0
      [void][double]::TryParse([string]$s.lat, [ref]$lat)
      [void][double]::TryParse([string]$s.lon, [ref]$lon)
      if ([string]::IsNullOrWhiteSpace($name) -or $lat -eq 0 -or $lon -eq 0) { continue }

      $a = To-Min ([string]$s.arriveTime)
      $d = To-Min ([string]$s.startTime)
      if ($null -eq $a -and $null -eq $d) { continue }
      if ($null -eq $a) { $a = $d }
      if ($null -eq $d) { $d = $a }

      $dd = 0
      [void][int]::TryParse([string]$s.dayDifference, [ref]$dd)
      $a += $dd * 1440
      $d += $dd * 1440

      [void]$stops.Add([pscustomobject]@{
        n = $name
        lat = [math]::Round($lat, 4)
        lon = [math]::Round($lon, 4)
        a = [int]$a
        d = [int]$d
      })
      if (-not $stations.ContainsKey($name)) {
        $stations[$name] = [pscustomobject]@{
          name = $name
          lat = [math]::Round($lat, 4)
          lon = [math]::Round($lon, 4)
        }
      }
    }

    if ($stops.Count -lt 3) { throw "stops < 3" }

    [void]$trains.Add([pscustomobject]@{
      code = $code
      from = $stops[0].n
      to = $stops[$stops.Count - 1].n
      stops = @($stops)
    })
    $ok++
    if ($ok % 10 -eq 0) { Write-Host "runtime $ok / $($candidates.Count)" -ForegroundColor DarkGray }
  } catch {
    $fail++
    Write-Warning "$code failed: $($_.Exception.Message)"
  }
  Start-Sleep -Milliseconds $DelayMs
}

$stationList = @($stations.Values | Sort-Object name)
$payload = [pscustomobject]@{
  date = ([datetime]::ParseExact($Date, 'yyyyMMdd', $null)).ToString('yyyy-MM-dd')
  source = '12306 station boards + travelServiceQrcodeTrainInfo'
  stations = $stationList
  trains = @($trains)
}
$json = $payload | ConvertTo-Json -Depth 10 -Compress
Save-Utf8 (Join-Path $root 'data.json') $json
Save-Utf8 (Join-Path $root 'data.js') ("window.TRAIN_DATA = " + $json + ";")

# 4. China GeoJSON
try {
  $geoPath = Join-Path $root 'china.js'
  if (-not (Test-Path $geoPath)) {
    $g = Invoke-WebRequest -Uri 'https://geo.datav.aliyun.com/areas_v3/bound/100000_full.json' -Headers @{'User-Agent'='Mozilla/5.0'} -UseBasicParsing -TimeoutSec 60
    $gc = if ($g.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($g.Content) } else { [string]$g.Content }
    Save-Utf8 $geoPath ("window.CHINA_GEO = " + $gc + ";")
    Write-Host "china.js saved" -ForegroundColor Green
  }
} catch {
  Write-Warning "china geojson failed: $($_.Exception.Message)"
}

Write-Host ""
Write-Host "成功 $ok / 失败 $fail / 车站 $($stationList.Count) / 车次 $($trains.Count)" -ForegroundColor Green
Write-Host "data.js: $([math]::Round((Get-Item (Join-Path $root 'data.js')).Length / 1KB, 1)) KB"
