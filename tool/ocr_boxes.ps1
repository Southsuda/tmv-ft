# OCR a screenshot and print every recognised word with its bounding box, so a
# tap target can be found by text instead of guessed from a layout that changes.
#
#   powershell -NoProfile -File tool/ocr_boxes.ps1 shot.png            # all words
#   powershell -NoProfile -File tool/ocr_boxes.ps1 shot.png baby       # only words containing "baby"
#
# Output: "<centreX> <centreY>  [x1,y1 x2,y2]  <word>" — the first two are exactly
# what `adb shell input tap` wants. Box coordinates are in the image's pixels,
# which for `screencap` is the device's raw resolution.
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [string]$Filter = ''
)

Add-Type -AssemblyName System.Runtime.WindowsRuntime | Out-Null

$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
})[0]

function Await($WinRtTask, $ResultType) {
    $asTask = $asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $netTask.Wait(-1) | Out-Null
    $netTask.Result
}

[Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime] | Out-Null
[Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null

$full = (Resolve-Path $Path).Path
$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($full)) ([Windows.Storage.StorageFile])
$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if ($null -eq $engine) { Write-Error 'no OCR engine for the user profile languages'; exit 1 }
$result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])

foreach ($line in $result.Lines) {
    foreach ($word in $line.Words) {
        $text = $word.Text
        if ($Filter -ne '' -and -not $text.ToLower().Contains($Filter.ToLower())) { continue }
        $r = $word.BoundingRect
        $cx = [int]($r.X + $r.Width / 2)
        $cy = [int]($r.Y + $r.Height / 2)
        $x1 = [int]$r.X; $y1 = [int]$r.Y
        $x2 = [int]($r.X + $r.Width); $y2 = [int]($r.Y + $r.Height)
        Write-Output ("{0} {1}  [{2},{3} {4},{5}]  {6}" -f $cx, $cy, $x1, $y1, $x2, $y2, $text)
    }
}
