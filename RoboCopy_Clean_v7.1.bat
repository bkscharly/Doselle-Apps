@echo off
rem RoboCopy Clean v7.1 Beta
rem Desarrolladores: AngellCharly y Mercy (asistente IA)
title RoboCopy Clean v7.1 Beta
setlocal EnableExtensions DisableDelayedExpansion
set "USB_SELF=%~f0"
powershell -NoProfile -Command "if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { exit 0 } else { exit 1 }" >nul 2>&1
if errorlevel 1 (
 powershell -NoProfile -Command "Start-Process -FilePath $env:USB_SELF -Verb RunAs"
 exit /b
)
powershell -NoProfile -Command "$p=[IO.File]::ReadAllText($env:USB_SELF); $i=$p.IndexOf('#'+'__PS_PAYLOAD__'); & ([scriptblock]::Create($p.Substring($i+('#'+'__PS_PAYLOAD__').Length)))"
echo.
pause
exit /b
#__PS_PAYLOAD__
$ErrorActionPreference='Stop'
function Ask($message) { (Read-Host "$message [S/N]") -match '^[Ss]$' }
function Run-Step($name,[scriptblock]$action) {
 Write-Host "`n=== $name ===" -ForegroundColor Cyan
 try { & $action } catch { Write-Warning $_.Exception.Message }
}
function Get-USBVolumes {
 $result=@(Get-Partition | Where-Object DriveLetter | ForEach-Object {
  $p=$_; $d=Get-Disk -Number $p.DiskNumber -ErrorAction SilentlyContinue
  if ($d -and $d.BusType -eq 'USB' -and -not $d.IsBoot -and -not $d.IsSystem) {
   $v=Get-Volume -DriveLetter $p.DriveLetter -ErrorAction SilentlyContinue
   [pscustomobject]@{Letter=[string]$p.DriveLetter; Disk=$d.Number; Label=$v.FileSystemLabel; Size=[math]::Round($p.Size/1GB,2); ReadOnly=$d.IsReadOnly; FS=$v.FileSystem}
  }
 })
 return $result
}
function Assert-Target {
 $p=Get-Partition -DriveLetter $chosen.Letter
 $d=Get-Disk -Number $p.DiskNumber
 if ($d.BusType -ne 'USB' -or $d.IsBoot -or $d.IsSystem -or $d.Number -ne $chosen.Disk -or $d.UniqueId -ne $diskId) { throw 'La unidad cambio o ya no es segura. Reinicia el programa.' }
}


function Assert-RescuePath($path) {
 while ($path) {
  if (Test-Path -LiteralPath $path) {
   $obj=Get-Item -LiteralPath $path -Force
   if ($obj.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Destino contiene un enlace; operacion cancelada.' }
  }
  $path=[IO.Path]::GetDirectoryName($path)
 }
}

function Restore-UserAttributes {
 Assert-Target
 $pending=New-Object 'System.Collections.Generic.Queue[string]'
 $pending.Enqueue($root)
 $ok=0; $failed=0; $skipped=0
 while ($pending.Count -gt 0) {
  Assert-Target
  $dir=$pending.Dequeue()
  try { $entries=@(Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop) }
  catch { $failed++; Write-Warning "No se pudo leer ${dir}: $($_.Exception.Message)"; continue }
  foreach ($item in $entries) {
   if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($item.PSIsContainer -and $item.Name -in 'System Volume Information','$RECYCLE.BIN','RECYCLER','RECYCLED')) { $skipped++; continue }
   try {
    if ($item.Attributes -band ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System)) {
     Assert-Target
     $item.Attributes=$item.Attributes -band (-bnot ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System))
     $ok++
    }
   } catch { $failed++; Write-Warning "No se pudo cambiar $($item.FullName): $($_.Exception.Message)" }
   if ($item.PSIsContainer) { $pending.Enqueue($item.FullName) }
  }
 }
 Write-Host "Atributos restaurados: $ok | Errores: $failed | Carpetas de sistema/enlaces omitidos: $skipped"
}

function Rescue-Verified($source,$dest,$patterns) {
 $report=Join-Path $dest ('Verificacion_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'.csv')
 $extensions=@($patterns | ForEach-Object {$_.Substring(1).ToLowerInvariant()})
 $queue=New-Object 'System.Collections.Generic.Queue[string]'
 $queue.Enqueue($source)
 $buffer=New-Object byte[] (4MB)
 $ok=0; $bad=0; $skipped=0; $streak=0; $stop=$false
 function Record-Recovery($name,$status,$bytes,$hash,$reason) {
  [pscustomobject]@{Archivo=$name;Estado=$status;BytesLeidos=$bytes;SHA256=$hash;Detalle=$reason} | Export-Csv -LiteralPath $report -Append -NoTypeInformation -Encoding UTF8
 }
 while ($queue.Count -gt 0 -and -not $stop) {
  Assert-Target
  $dir=$queue.Dequeue()
  try { $entries=@(Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop) } catch { Record-Recovery $dir 'DIRECTORIO_ILEGIBLE' 0 '' $_.Exception.Message; $bad++; $streak++; if($streak -ge 3){break}; continue }
  foreach ($entry in $entries) {
   if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {continue}
   if ($entry.PSIsContainer) { if ($entry.Name -notin 'System Volume Information','$RECYCLE.BIN','RECYCLER','RECYCLED') { $queue.Enqueue($entry.FullName) }; continue }
   if ($entry.Extension.ToLowerInvariant() -notin $extensions) {continue}
   Assert-Target
   $relative=$entry.FullName.Substring($source.Length)
   $out=Join-Path $dest $relative
   $parent=[IO.Path]::GetDirectoryName($out)
   Assert-RescuePath $parent; Assert-RescuePath $out
   if (Test-Path -LiteralPath $out) { $skipped++; Record-Recovery $relative 'EXISTENTE_NO_VERIFICADO' 0 '' 'No se sobrescribe'; continue }
   if ($entry.Length -eq 0) { $bad++; Record-Recovery $relative 'VACIO' 0 '' 'No se copia'; continue }
   New-Item -ItemType Directory -Path $parent -Force | Out-Null
   $temp=Join-Path $parent ('.rescate_'+[guid]::NewGuid().ToString('N')+'.partial')
   $inStream=$null; $outStream=$null; $sha=$null; $offset=[long]0; $expected=[long]$entry.Length; $digest=''; $failure=$null
   try {
    $sha=[Security.Cryptography.SHA256]::Create()
    $outStream=[IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    while ($offset -lt $expected) {
     $want=[int][Math]::Min([long]$buffer.Length,$expected-$offset)
     $got=0; $lastError=''
     for ($attempt=0;$attempt -lt 3;$attempt++) {
      try {
       if ($null -eq $inStream) { $inStream=[IO.File]::Open($entry.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read) }
       $inStream.Position=$offset
       $got=0
       while ($got -lt $want) { $n=$inStream.Read($buffer,$got,$want-$got); if ($n -le 0) {throw 'Fin inesperado del archivo'}; $got+=$n }
       break
      } catch { $lastError=$_.Exception.Message; $got=0; if ($inStream) {$inStream.Dispose();$inStream=$null}; if ($attempt -lt 2) {Start-Sleep -Milliseconds 500} }
     }
     if ($got -ne $want) {throw "Bloque ilegible en byte $offset : $lastError"}
     $outStream.Write($buffer,0,$got)
     [void]$sha.TransformBlock($buffer,0,$got,$buffer,0)
     $offset+=$got
     Write-Progress -Activity 'Rescate verificado' -Status $relative -PercentComplete ([int](100*$offset/$expected))
    }
    if ($inStream.Length -ne $expected) {throw 'Cambio el tamano del origen'}
    [void]$sha.TransformFinalBlock([byte[]]@(),0,0)
    $digest=[BitConverter]::ToString($sha.Hash).Replace('-','')
    $outStream.Flush($true); $outStream.Dispose(); $outStream=$null
    if ((Get-Item -LiteralPath $temp).Length -ne $expected -or (Get-FileHash -LiteralPath $temp -Algorithm SHA256).Hash -ne $digest) {throw 'Verificacion de destino fallida'}
    Assert-RescuePath $out
    [IO.File]::Move($temp,$out)
   } catch { $failure=$_.Exception.Message } finally { if($inStream){$inStream.Dispose()}; if($outStream){$outStream.Dispose()}; if($sha){$sha.Dispose()}; if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue} }
   if ($failure) { $bad++;$streak++; Record-Recovery $relative 'RECHAZADO' $offset '' $failure; Write-Warning "$relative : $failure" } else { $ok++;$streak=0; Record-Recovery $relative 'COPIA_VERIFICADA' $offset $digest ''; Write-Host "OK $relative" }
   if ($streak -ge 3) { $stop=$true; Write-Warning 'Tres fallos consecutivos: detenido para evitar insistir sobre una unidad inestable.'; break }
  }
 }
 Write-Progress -Activity 'Rescate verificado' -Completed
 Write-Host "Verificados: $ok | Rechazados/errores: $bad | Existentes omitidos: $skipped | Registro: $report"
 Write-Warning 'SHA256 verifica igualdad con bytes leidos, no que el contenido original sea correcto. No abras archivos sin analizarlos.'
}
function Recovery-Deep($dest) {
 Write-Host 'Fase profunda: TestDisk (listar/copiar) y PhotoRec (firmas), sobre una imagen de disco existente.'
 Write-Warning 'No uses Write, Repair o formatos en el origen. PhotoRec puede recuperar malware y perder nombres. Guarda su salida aparte.'
 if (-not (Ask 'Continuar a la fase profunda opcional?')) {return}
 $image=(Read-Host 'Ruta de imagen RAW .img/.dd/.raw creada con ddrescue; 0 para instrucciones').Trim().Trim('"')
 if ($image -eq '0') {Write-Host 'Crea una imagen con GNU ddrescue desde Linux en otro disco, con mapa de bloques. No uses la USB como destino.'; Start-Process 'https://www.gnu.org/software/ddrescue/manual/ddrescue_manual.html'; return}
 if ($image -notmatch '^[A-Za-z]:\\' -or [IO.Path]::GetExtension($image) -notin '.img','.dd','.raw') {throw 'Selecciona una imagen RAW local existente.'}
 $image=[IO.Path]::GetFullPath($image); Assert-RescuePath $image
 if (-not (Test-Path -LiteralPath $image -PathType Leaf)) {throw 'Imagen no encontrada.'}
 $ip=Get-Partition -DriveLetter $image.Substring(0,1); if ($ip.DiskNumber -eq $chosen.Disk) {throw 'Imagen en disco de origen no permitida.'}
 $tools=(Read-Host 'Ruta de carpeta oficial TestDisk/PhotoRec extraida en disco interno; 0 para descarga').Trim().Trim('"')
 if ($tools -eq '0') {Start-Process 'https://www.cgsecurity.org/wiki/TestDisk_Descargar';return}
 if ($tools -notmatch '^[A-Za-z]:\\') {throw 'Ruta de herramientas invalida.'}
 $tools=[IO.Path]::GetFullPath($tools); Assert-RescuePath $tools
 $tp=Get-Partition -DriveLetter $tools.Substring(0,1); $td=Get-Disk -Number $tp.DiskNumber
 if ($td.BusType -in 'USB','Unknown' -or $tp.DiskNumber -eq $chosen.Disk) {throw 'Herramientas deben estar en un disco interno de confianza.'}
 $test=Join-Path $tools 'testdisk_win.exe'; $photo=Join-Path $tools 'photorec_win.exe'
 foreach($exe in @($test,$photo)){Assert-RescuePath $exe; if(-not (Test-Path -LiteralPath $exe -PathType Leaf)){throw "Falta $exe"}}
 $deep=Join-Path $dest ('Profundo_NO_VERIFICADO_'+[guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $deep | Out-Null
 Write-Host "Destino sugerido para ambas herramientas: $deep"
 if (Ask 'Ejecutar TestDisk oficial sobre la imagen? Solo listar/copiar archivos, no reparar') { & $test $image }
 if (Ask 'Ejecutar PhotoRec sobre la imagen? Selecciona formatos y destino indicado') { & $photo /d $deep $image }
 Write-Warning 'Los archivos de fase profunda no pasan automaticamente la verificacion SHA256. Revisalos por separado y analiza malware.'
}

function Rescue-USB {
 Assert-Target
 Write-Host 'RESCATE DE ARCHIVOS' -ForegroundColor Cyan
 Write-Host '1. Normal (ROBOCOPY, sin cambios)'
 Write-Host '2. Avanzado (RAM, SHA256, fase profunda opcional)'
 Write-Host '0. Volver'
 $level=Read-Host 'Modo de rescate'
 if ($level -notin '1','2') {return}
 Write-Warning 'Si la USB congela Windows o se desconecta, detente. Para fallas fisicas usa ddrescue desde otro sistema. No se modifica el origen.'
 Write-Warning 'Usa una PC limpia si sospechas infeccion en Windows. No abras archivos recuperados antes de analizarlos. El filtro no garantiza ausencia de malware.'
 Write-Host '1. Videos y audio (prioridad para tus series)'
 Write-Host '2. Fotos e imagenes'
 Write-Host '3. Documentos comunes (sin macros ni archivos comprimidos)'
 Write-Host '4. Todos los tipos anteriores'
 Write-Host '0. Volver'
 $kind=Read-Host 'Tipo de rescate'
 $media=@('*.mp4','*.mkv','*.avi','*.mov','*.wmv','*.m4v','*.mpg','*.mpeg','*.webm','*.ts','*.mp3','*.wav','*.flac','*.m4a','*.aac','*.srt','*.ass','*.vtt')
 $photo=@('*.jpg','*.jpeg','*.png','*.gif','*.bmp','*.tif','*.tiff','*.webp','*.heic')
 $docs=@('*.pdf','*.txt','*.csv','*.docx','*.xlsx','*.pptx','*.odt','*.ods')
 $patterns=@(switch ($kind) { '1' {$media} '2' {$photo} '3' {$docs} '4' {$media+$photo+$docs} default {return} })
 if (-not $patterns.Count) { return }
 if ($chosen.FS -notin 'FAT','FAT32','exFAT','NTFS') { throw 'Por seguridad este rescate se limita a FAT/FAT32/exFAT/NTFS. Para otros sistemas utiliza una imagen de disco y herramientas de recuperacion.' }
 $fixed=@(Get-Partition | Where-Object DriveLetter | ForEach-Object {
  $part=$_; $disk=Get-Disk -Number $part.DiskNumber -ErrorAction SilentlyContinue
  if ($disk -and $disk.Number -ne $chosen.Disk -and $disk.BusType -notin 'USB','Unknown') {
   $v=Get-Volume -DriveLetter $part.DriveLetter -ErrorAction SilentlyContinue
   if ($v -and $v.DriveType -eq 'Fixed' -and $v.FileSystem -eq 'NTFS') { [pscustomobject]@{Letter=[string]$part.DriveLetter; Free=$v.SizeRemaining; Disk=$disk.Number} }
  }
 })
 if (-not $fixed.Count) { throw 'No hay destino interno NTFS disponible.' }
 for ($i=0;$i -lt $fixed.Count;$i++) { Write-Host ('{0}. {1}: libre {2:N2} GB' -f ($i+1),$fixed[$i].Letter,($fixed[$i].Free/1GB)) }
 $answer=(Read-Host 'Ruta completa de destino (ej. D:\Recuperacion\Series; 0 cancela)').Trim().Trim('"')
 if ($answer -eq '0') { return }
 if ($answer -notmatch '^[A-Za-z]:\\' -or $answer.Substring(2) -match '[:*?"<>|]') { throw 'Introduce una ruta absoluta de disco local.' }
 $dest=[IO.Path]::GetFullPath($answer)
 $letter=$dest.Substring(0,1).ToUpperInvariant()
 $target=@($fixed | Where-Object Letter -eq $letter)
 if ($target.Count -ne 1) { throw 'El destino debe estar en un disco interno NTFS distinto de la USB.' }
 $target=$target[0]
 if ($dest.TrimEnd('\') -eq ($letter+':')) { throw 'Elige una carpeta, no la raiz del disco.' }
 $dest=$dest.TrimEnd('\')
 $report=Join-Path $dest 'Rescate.log'
 Assert-RescuePath $dest
 Assert-RescuePath $report
 if (Test-Path -LiteralPath $dest -PathType Leaf) { throw 'La ruta corresponde a un archivo.' }
 if (Test-Path -LiteralPath $report -PathType Container) { throw 'Rescate.log es una carpeta.' }
 Write-Host "Origen: $root  Destino: $dest"
 Write-Host 'Reutiliza el mismo destino para reanudar. No borra archivos existentes ni usa /MIR. Puede actualizar copias incompletas o distintas.'
 Write-Host ('Espacio libre: {0:N2} GB; capacidad de origen: {1} GB. No se recorre la USB para calcular el total antes de copiar.' -f ($target.Free/1GB),$chosen.Size)
 if (-not (Ask 'Iniciar rescate en el modo seleccionado?')) { return }
 Assert-Target
 $dp=Get-Partition -DriveLetter $target.Letter
 if ($dp.DiskNumber -ne $target.Disk -or $dp.DiskNumber -eq $chosen.Disk) { throw 'El destino cambio.' }
 Assert-RescuePath $dest
 Assert-RescuePath $report
 New-Item -ItemType Directory -Path $dest -Force | Out-Null
 if ($level -eq '2') { Rescue-Verified $root $dest $patterns; Recovery-Deep $dest; return }
 $argsCopy=@(($root+'.'),$dest)+$patterns+@('/S','/Z','/R:0','/W:0','/COPY:DT','/DCOPY:T','/FFT','/XJ','/XJD','/XJF','/NP','/TEE',('/LOG+:'+$report),'/XD','System Volume Information','$RECYCLE.BIN','RECYCLER','RECYCLED','/XF','autorun.inf','desktop.ini','*.lnk','*.exe','*.scr','*.bat','*.cmd','*.vbs','*.js','*.ps1','*.dll','*.msi','*.hta','*.com','*.url')
 & robocopy.exe @argsCopy
 $rc=$LASTEXITCODE
 Write-Host "Codigo ROBOCOPY: $rc. Registro: $report"
 if ($rc -ge 8) { Write-Warning 'Hubo errores de copia. Revisa el registro; algunos archivos pueden estar incompletos. No insistas si hay bloqueos.' } else { Write-Host 'ROBOCOPY no informo fallos de copia. Esto no certifica integridad ni ausencia de malware.' }
 Write-Host 'No abras los archivos. Analiza el destino desde un sistema limpio antes de utilizarlos.'
}


function Get-ScriptCandidates {
 $usbLetters=@(Get-USBVolumes | ForEach-Object {$_.Letter})
 $selfChain=@($PID); $next=$PID
 for($i=0;$i -lt 20;$i++) { $parent=Get-CimInstance Win32_Process -Filter "ProcessId=$next" -ErrorAction SilentlyContinue; if(!$parent -or !$parent.ParentProcessId -or $parent.ParentProcessId -in $selfChain){break}; $next=$parent.ParentProcessId; $selfChain+=$next }
 foreach($proc in Get-CimInstance Win32_Process) {
  if($proc.ProcessId -in $selfChain -or $proc.ProcessId -le 4){continue}
  $why=@(); $path=[string]$proc.ExecutablePath; $cmd=[string]$proc.CommandLine
  if($proc.Name -in 'wscript.exe','cscript.exe','mshta.exe','powershell.exe','pwsh.exe'){$why+='Interprete de scripts'}
  if($path -match '(?i)\\(AppData|Temp|ProgramData)\\'){$why+='Ruta de usuario/temporal'}
  foreach($letter in $usbLetters){if($letter -and ($path -match ('(?i)^'+[regex]::Escape($letter+':\')) -or $cmd -match [regex]::Escape($letter+':\'))){$why+='Referencia USB';break}}
  if(!$why.Count){continue}
  $sig='No comprobada'; if($path -match '^[A-Za-z]:\\' -and $path -notmatch '^\\\\'){try{$sig=[string](Get-AuthenticodeSignature -LiteralPath $path -ErrorAction Stop).Status}catch{}}
  [pscustomobject]@{PID=$proc.ProcessId;Nombre=$proc.Name;Padre=$proc.ParentProcessId;Creado=$proc.CreationDate;Ruta=$path;Argumentos=$cmd;Firma=$sig;Motivo=($why -join '; ')}
 }
}
function Inspect-WindowsProcesses($folder,[switch]$AllowStop) {
 $rows=@(Get-ScriptCandidates); $rows | Export-Csv -LiteralPath (Join-Path $folder 'procesos.csv') -NoTypeInformation -Encoding UTF8
 $rows | Format-List PID,Nombre,Padre,Ruta,Argumentos,Firma,Motivo
 Write-Host 'Son indicadores, NO pruebas de malware. El informe puede incluir argumentos privados.'
 if(!$AllowStop -or !$rows.Count){return}
 do {
  $answer=Read-Host 'PID de proceso confirmado malicioso para detener (ENTER termina)'; if(!$answer){break}
  $idNum=0; if(![int]::TryParse($answer,[ref]$idNum)){continue}
  $old=$rows | Where-Object PID -eq $idNum | Select-Object -First 1
  if(!$old){Write-Warning 'PID no incluido en el inventario.';continue}
  $old | Format-List
  if(!(Ask 'Confirmas que este proceso es malicioso? Detener puede causar perdida de trabajo')){continue}
  $current=Get-ScriptCandidates | Where-Object PID -eq $idNum | Select-Object -First 1
  if(!$current -or $current.Creado -ne $old.Creado -or $current.Ruta -ne $old.Ruta -or $current.Argumentos -ne $old.Argumentos){Write-Warning 'Proceso cambio o termino.';continue}
  if($current.Nombre -notin 'wscript.exe','cscript.exe','mshta.exe','powershell.exe','pwsh.exe' -and $current.Firma -eq 'Valid'){Write-Warning 'Ejecutable firmado: no se detiene desde esta herramienta.';continue}
  Run-Step 'Detener proceso seleccionado' {Stop-Process -Id $idNum -Force -ErrorAction Stop; Write-Host "PID detenido: $idNum"}
 } while($true)
}
function Inspect-Persistence($folder) {
 $file=Join-Path $folder 'persistencia.txt'
 & {
  foreach($hive in 'HKCU','HKLM','HKLM\SOFTWARE\WOW6432Node') {
   foreach($key in 'Run','RunOnce') {
    $base=if($hive -like '*WOW6432Node'){'HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion'}else{$hive+'\Software\Microsoft\Windows\CurrentVersion'}
    $regPath='Registry::'+($base -replace '^HKCU','HKEY_CURRENT_USER' -replace '^HKLM','HKEY_LOCAL_MACHINE')+'\'+$key
    if(Test-Path -LiteralPath $regPath){Get-ItemProperty -LiteralPath $regPath | Format-List * | Out-String}
   }
  }
  Get-CimInstance Win32_StartupCommand | Format-List Name,Command,Location,User | Out-String
  foreach($dir in ([Environment]::GetFolderPath('Startup')),([Environment]::GetFolderPath('CommonStartup'))){if($dir){Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue | Select-Object FullName | Out-String}}
  Get-ScheduledTask | Select-Object TaskName,TaskPath,State,@{n='Acciones';e={($_.Actions | ForEach-Object { $_.Execute+' '+$_.Arguments }) -join '; '}} | Format-List | Out-String
  Get-CimInstance Win32_Service | Format-List Name,StartMode,State,PathName | Out-String
  foreach($class in '__EventFilter','CommandLineEventConsumer','ActiveScriptEventConsumer','__FilterToConsumerBinding'){Get-CimInstance -Namespace root/subscription -ClassName $class -ErrorAction SilentlyContinue | Format-List * | Out-String}
 } | Out-File -LiteralPath $file -Encoding UTF8
 Write-Host "Inventario de persistencia (no se modifica registro): $file"
}
function New-SecurityReport {
 $base=Join-Path $env:LOCALAPPDATA 'RoboCopyClean'
 $folder=Join-Path $base ('Windows_'+[guid]::NewGuid().ToString('N'))
 New-Item -ItemType Directory -Path $folder -Force | Out-Null
 return $folder
}
function Assert-SignedScanner($path,$publisher) {
 $item=Get-Item -LiteralPath $path -ErrorAction Stop
 if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Ejecutable no valido.'}
 $sig=Get-AuthenticodeSignature -LiteralPath $item.FullName
 if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch $publisher){throw 'Firma digital o editor no valido. Ejecucion cancelada.'}
 Write-Host ('Editor: '+$sig.SignerCertificate.Subject); Get-FileHash -LiteralPath $path -Algorithm SHA256 | Format-List
}
function Run-SafetyScanner($folder) {
 if(!(Ask 'Descargar copia actualizada de MSERT de Microsoft y abrir su interfaz?')){return}
 $url=if([Environment]::Is64BitOperatingSystem){'https://go.microsoft.com/fwlink/?LinkId=212732'}else{'https://go.microsoft.com/fwlink/?LinkId=212733'}
 $file=Join-Path $folder 'msert.exe'
 Invoke-WebRequest -Uri $url -UseBasicParsing -OutFile $file
 Assert-SignedScanner $file 'CN=Microsoft Corporation(?:,|$)'
 Write-Host 'Selecciona examen completo en la interfaz. Revisa y confirma las acciones de limpieza.'
 $p=Start-Process -FilePath $file -Wait -PassThru; Write-Host "MSERT codigo de salida: $($p.ExitCode)"
 $log=Join-Path $env:SystemRoot 'debug\msert.log'; if(Test-Path -LiteralPath $log){Copy-Item -LiteralPath $log -Destination (Join-Path $folder 'msert.log')}
}
function Run-AutorunsReport($folder) {
 if(!(Ask 'Descargar Autoruns oficial y generar inventario local? Aceptaras la licencia Sysinternals al continuar')){return}
 $archive=Join-Path $folder 'Autoruns.zip'; $target=Join-Path $folder 'Autoruns'
 Invoke-WebRequest -Uri 'https://download.sysinternals.com/files/Autoruns.zip' -UseBasicParsing -OutFile $archive
 # Extract only the expected console executable, not arbitrary archive paths.
 Add-Type -AssemblyName System.IO.Compression.FileSystem
 New-Item -ItemType Directory -Path $target | Out-Null
 $name=if($env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'ARM64'){'autorunsc64a.exe'}elseif([Environment]::Is64BitOperatingSystem){'autorunsc64.exe'}else{'autorunsc.exe'}
 $zip=[IO.Compression.ZipFile]::OpenRead($archive); $exe=Join-Path $target $name
 try {$entry=$zip.Entries | Where-Object {$_.FullName -ieq $name} | Select-Object -First 1; if(!$entry -or $entry.Length -gt 50MB){throw 'Ejecutable esperado no encontrado'}; [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$exe,$false)}finally{$zip.Dispose()}
 Assert-SignedScanner $exe 'CN=Microsoft Corporation(?:,|$)'
 if(!(Ask 'Aceptas la licencia Sysinternals para ejecutar Autorunsc?')){return}
 $out=Join-Path $folder 'autoruns.csv'; $err=Join-Path $folder 'autoruns_error.txt'
 $p=Start-Process -FilePath $exe -ArgumentList '-accepteula','-a','*','-c','-h','-s' -RedirectStandardOutput $out -RedirectStandardError $err -Wait -PassThru
 Write-Host "Autoruns codigo $($p.ExitCode). Informe: $out"
}
function Run-KVRT($folder) {
 if(!(Ask 'Usar Kaspersky KVRT opcional? Descarga manual oficial, licencia y limpieza en su interfaz')){return}
 Start-Process 'https://support.kaspersky.com/us/kvrt2020?page=kb'
 $path=(Read-Host 'Ruta completa del KVRT.exe descargado en disco interno (ENTER omite)').Trim().Trim('"'); if(!$path){return}
 if($path -notmatch '^[A-Za-z]:\\'){throw 'Se requiere ruta local absoluta'}
 $disk=Get-Partition -DriveLetter $path.Substring(0,1) | Get-Disk
 if($disk.BusType -eq 'USB' -or (New-Object IO.DriveInfo($path.Substring(0,1))).DriveType -ne 'Fixed'){throw 'Usa un disco interno'}
 $copy=Join-Path $folder 'KVRT.exe'; Copy-Item -LiteralPath $path -Destination $copy
 Assert-SignedScanner $copy '(?i)CN=[^,]*Kaspersky[^,]*(,|$)'
 $p=Start-Process -FilePath $copy -Wait -PassThru; Write-Host "KVRT codigo de salida: $($p.ExitCode). Consulta su informe propio."
}
function Windows-MultiEngine {
 Write-Warning 'Desconecta USB infectadas. Guarda tu trabajo. Ejecuta los motores uno por uno. No desactives el antivirus.'
 if(!(Ask 'Iniciar limpieza avanzada Windows?')){return}
 $folder=New-SecurityReport; Write-Host "Informes: $folder"
 Run-Step 'Procesos sospechosos' {Inspect-WindowsProcesses $folder -AllowStop}
 Run-Step 'Persistencia' {Inspect-Persistence $folder}
 Run-Step 'Autoruns' {Run-AutorunsReport $folder}
 if(Ask 'Actualizar Defender y realizar examen completo?') {
  Run-Step 'Firmas Defender' {Update-MpSignature}
  Run-Step 'Examen completo Defender' {Start-MpScan -ScanType FullScan; Write-Host 'Comprueba en Seguridad de Windows que el examen haya terminado.'}
  if(Ask 'Confirmas que el examen termino y deseas remediar amenazas activas de todo Windows?'){Run-Step 'Remediacion Defender' {Remove-MpThreat}}
 }
 if(Ask 'Confirmas que no hay otro examen activo? Continuar con MSERT'){Run-Step 'Microsoft Safety Scanner' {Run-SafetyScanner $folder}}
 if(Ask 'Confirmas que no hay otro examen activo? Continuar con KVRT'){Run-Step 'KVRT' {Run-KVRT $folder}}
 Run-Step 'Estado posterior Defender' {Get-MpThreatDetection | Format-List ThreatID,Resources,ActionSuccess,ThreatStatusErrorCode,InitialDetectionTime}
 Run-Step 'Procesos posteriores' {$after=Join-Path $folder 'posterior'; New-Item -ItemType Directory -Path $after | Out-Null; Inspect-WindowsProcesses $after; Inspect-Persistence $after}
 Write-Host "Proceso terminado. Revisa informes en $folder. No implica sistema libre de malware."
}

function Windows-Diagnostic {
 $log=Join-Path $env:TEMP ('Windows_Diagnostico_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'.txt')
 Start-Transcript -Path $log | Out-Null
 try {
 do {
 Write-Host "`nWINDOWS 10 / 11 - DIAGNOSTICO" -ForegroundColor Cyan
 Write-Host '1. Informe rapido (seguridad, rendimiento, inicio y eventos)'
 Write-Host '2. Actualizar Defender y examen rapido'
 Write-Host '3. Examen completo de Windows'
 Write-Host '4. Limpieza avanzada MULTI-ENGINE (Defender, MSERT, KVRT, Autoruns)'
 Write-Host '5. Defender sin conexion (reinicio)'
 Write-Host '6. Verificar integridad Windows (DISM ScanHealth y SFC verifyonly)'
 Write-Host '7. Reparar Windows (DISM RestoreHealth y SFC scannow)'
 Write-Host '8. Microsoft Safety Scanner (descargar y ejecutar)'
 Write-Host '9. Historial detallado de amenazas'
 Write-Host '0. Volver al menu principal'
 $w=Read-Host 'Opcion'
 switch ($w) {
 '1' {
 Run-Step 'Sistema operativo' { Get-CimInstance Win32_OperatingSystem | Format-List Caption,Version,BuildNumber,LastBootUpTime,FreePhysicalMemory,TotalVisibleMemorySize }
 Run-Step 'Defender' { Get-MpComputerStatus | Format-List AMServiceEnabled,AntivirusEnabled,RealTimeProtectionEnabled,BehaviorMonitorEnabled,IsTamperProtected,AntivirusSignatureLastUpdated,QuickScanEndTime,FullScanEndTime }
 Run-Step 'Antivirus registrados' { Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct | Select-Object displayName,productState | Format-Table -AutoSize }
 Run-Step 'Amenazas detectadas' { Get-MpThreatDetection | Format-List ThreatID,Resources,ProcessName,ActionSuccess,ThreatStatusErrorCode,InitialDetectionTime }
 Run-Step 'Procesos con mayor CPU acumulada' { Get-Process | Sort-Object CPU -Descending | Select-Object -First 15 Name,Id,CPU,WorkingSet,Path | Format-Table -AutoSize -Wrap }
 Run-Step 'Programas de inicio' { Get-CimInstance Win32_StartupCommand | Format-List Name,Command,Location,User }
 Run-Step 'Tareas programadas no Microsoft (inventario, no diagnostico de malware)' { Get-ScheduledTask | Where-Object {$_.TaskPath -notlike '\Microsoft\*'} | Select-Object TaskName,TaskPath,State | Format-Table -AutoSize }
 Run-Step 'Servicios automaticos' { Get-CimInstance Win32_Service -Filter "StartMode='Auto'" | Select-Object Name,State,PathName | Format-Table -AutoSize -Wrap }
 Run-Step 'Firewall' { Get-NetFirewallProfile | Format-Table Name,Enabled }
 Run-Step 'Discos internos' { Get-Disk | Where-Object BusType -ne USB | Format-Table Number,FriendlyName,HealthStatus,OperationalStatus,IsReadOnly }
 Run-Step 'Errores recientes de almacenamiento (7 dias)' { Get-WinEvent -FilterHashtable @{LogName='System';StartTime=(Get-Date).AddDays(-7);Id=7,11,51,55,129,153,157} -MaxEvents 40 | Format-List TimeCreated,ProviderName,Id,Message }
 Run-Step 'Eventos Defender recientes' { Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-Windows Defender/Operational';StartTime=(Get-Date).AddDays(-7);Id=1116,1117,1118,1119,5001,5007} -MaxEvents 40 | Format-List TimeCreated,Id,Message }
 }
 '2' { Run-Step 'Actualizar firmas' { Update-MpSignature }; Run-Step 'Examen rapido' { Start-MpScan -ScanType QuickScan } }
 '3' { if (Ask 'Iniciar examen completo? Puede tardar y consumir recursos') { Run-Step 'Examen completo' { Start-MpScan -ScanType FullScan } } }
 '4' { Windows-MultiEngine }
 '5' { if (Ask 'Guardaste tus trabajos y tienes la clave de recuperacion BitLocker si aplica? Reiniciar para examen offline') { Run-Step 'Defender offline' { Start-MpWDOScan } } }
 '6' { Run-Step 'DISM ScanHealth' { & dism.exe /Online /Cleanup-Image /ScanHealth; Write-Host "Codigo: $LASTEXITCODE" }; Run-Step 'SFC verifyonly' { & sfc.exe /verifyonly; Write-Host "Codigo: $LASTEXITCODE" } }
 '7' { if (Ask 'Respaldaste los datos? Reparar componentes y archivos del sistema Windows') { Run-Step 'DISM RestoreHealth' { & dism.exe /Online /Cleanup-Image /RestoreHealth; Write-Host "Codigo: $LASTEXITCODE" }; Run-Step 'SFC scannow' { & sfc.exe /scannow; Write-Host "Codigo: $LASTEXITCODE" } } }
 '8' { Run-SafetyScanner (New-SecurityReport) }
 '9' { Run-Step 'Historial de amenazas' { Get-MpThreat | Format-List *; Get-MpThreatDetection | Format-List * } }
 }
 } while ($w -ne '0')
 } finally { Stop-Transcript | Out-Null; Write-Host "Informe: $log" }
}


function Get-PhysicalUSB([int]$num) {
 $d=Get-Disk -Number $num -ErrorAction Stop
 if ($d.BusType -ne 'USB' -or $d.IsBoot -or $d.IsSystem -or $d.IsOffline -or $d.IsReadOnly -or $d.HealthStatus -ne 'Healthy') {throw 'Disco no apto o no seguro.'}
 $c=Get-CimInstance Win32_DiskDrive -Filter "Index=$num" -ErrorAction Stop
 if (!$c -or [string]::IsNullOrWhiteSpace($c.PNPDeviceID) -or [string]::IsNullOrWhiteSpace($d.Path)) {throw 'No se pudo establecer identidad fisica.'}
 [pscustomobject]@{Number=$num; Size=[long]$d.Size; Pnp=[string]$c.PNPDeviceID; Path=[string]$d.Path; Serial=[string]$d.SerialNumber; Disk=$d}
}
function Assert-PhysicalUSB($identity) {
 $now=Get-PhysicalUSB $identity.Number
 if ($now.Pnp -ne $identity.Pnp -or $now.Path -ne $identity.Path -or $now.Size -ne $identity.Size -or $now.Serial -ne $identity.Serial) {throw 'Identidad fisica cambio. Detenido.'}
 $now.Disk
}
function Get-LayoutPartitions([int]$num) {
 @(Get-Partition -DiskNumber $num -ErrorAction SilentlyContinue)
}
function Add-ProtectedNTFS($id) {
 $num=$id.Number
 $d=Assert-PhysicalUSB $id
 $parts=@(Get-LayoutPartitions $num)
 if ($parts.Count -ne 1 -or ($parts[0] | Get-Volume -ErrorAction Stop).FileSystem -ne 'FAT32' -or $d.LargestFreeExtent -lt 32MB) {throw 'Se requiere una sola FAT32 valida y al menos 32 MiB libres.'}
 Write-Host 'Crear NTFS en espacio libre' -ForegroundColor Cyan
 $b=New-Partition -DiskNumber $num -UseMaximumSize -AssignDriveLetter -ErrorAction Stop
 $null=Assert-PhysicalUSB $id
 Write-Host 'Formatear nueva NTFS' -ForegroundColor Cyan
 $b | Format-Volume -FileSystem NTFS -NewFileSystemLabel 'USB_PROTEGIDA' -Confirm:$false -ErrorAction Stop | Out-Host
 $null=Assert-PhysicalUSB $id
 $b=Get-Partition -DiskNumber $num -PartitionNumber $b.PartitionNumber -ErrorAction Stop
 if (!$b.DriveLetter -or ($b | Get-Volume -ErrorAction Stop).FileSystem -ne 'NTFS') {throw 'NTFS no verificada.'}
 Write-Host 'Aplicar proteccion NTFS' -ForegroundColor Cyan
 Set-ProtectedRoot ($b.DriveLetter+':\')
 $null=Assert-PhysicalUSB $id
 Get-Partition -DiskNumber $num | Get-Volume | Format-Table DriveLetter,FileSystem,Size | Out-Host
 Write-Host 'Proceso completado: NTFS protegida; FAT32 permanece escribible.' -ForegroundColor Green
}
function New-ProtectedLayout([int]$num) {
 $id=Get-PhysicalUSB $num
 $d=$id.Disk
 $size=[long][math]::Min([math]::Floor(($d.Size-8MB)*0.98/1MB)*1MB,32GB)
 if ($size -lt 128MB -or ($d.Size-$size) -lt 40MB -or $d.Size -gt 2TB) {throw 'Capacidad fuera del rango soportado.'}
 $d | Format-List Number,FriendlyName,SerialNumber,Size | Out-Host
 Write-Host ('FAT32: {0:N2} GiB; NTFS: {1:N2} GiB aprox.' -f ($size/1GB),(($d.Size-$size)/1GB))
 Write-Warning 'BORRA TODOS LOS ARCHIVOS Y PARTICIONES. Solo NTFS admite ACL.'
 if (!(Ask "Confirmas respaldo y borrado TOTAL del disco USB $num?")) {Write-Host 'Cancelado. No se modifico el disco.'; return}
 $stage='Validacion'
 try {
  $d=Assert-PhysicalUSB $id
  $stage='Eliminar particiones anteriores'; Write-Host $stage -ForegroundColor Cyan
  if ($d.PartitionStyle -eq 'MBR') {
   foreach ($old in @(Get-LayoutPartitions $num)) {
    $null=Assert-PhysicalUSB $id
    Remove-Partition -DiskNumber $num -PartitionNumber $old.PartitionNumber -Confirm:$false -ErrorAction Stop
   }
  } elseif ($d.PartitionStyle -ne 'RAW') {
   Clear-Disk -Number $num -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop
  }
  $stage='Actualizar almacenamiento e inicializar MBR'; Write-Host $stage -ForegroundColor Cyan
  Update-HostStorageCache -ErrorAction Stop
  $d=Assert-PhysicalUSB $id
  if ($d.PartitionStyle -eq 'RAW') {Initialize-Disk -Number $num -PartitionStyle MBR -ErrorAction Stop | Out-Null}
  $d=Assert-PhysicalUSB $id
  if ($d.PartitionStyle -ne 'MBR' -or $d.NumberOfPartitions -ne 0) {throw 'Estado inesperado tras eliminar particiones.'}
  $stage='Crear FAT32'; Write-Host $stage -ForegroundColor Cyan
  $a=New-Partition -DiskNumber $num -Size $size -AssignDriveLetter -ErrorAction Stop
  $null=Assert-PhysicalUSB $id
  $stage='Formatear FAT32'; Write-Host $stage -ForegroundColor Cyan
  $a | Format-Volume -FileSystem FAT32 -NewFileSystemLabel 'USB_DATOS' -Confirm:$false -ErrorAction Stop | Out-Host
  $null=Assert-PhysicalUSB $id
  $a=Get-Partition -DiskNumber $num -PartitionNumber $a.PartitionNumber -ErrorAction Stop
  if (!$a.DriveLetter -or ($a | Get-Volume -ErrorAction Stop).FileSystem -ne 'FAT32') {throw 'FAT32 no verificada.'}
  $stage='Completar NTFS y ACL (misma rutina de opcion 2)'; Write-Host $stage -ForegroundColor Cyan
  Add-ProtectedNTFS $id
 } catch {
  Write-Warning "Fallo en etapa ${stage}: $($_.Exception.Message)"
  Write-Warning 'No se repetira el borrado. Si FAT32 existe, usa opcion 2; si NTFS existe, usa opcion 3.'
  try { $null=Assert-PhysicalUSB $id; Get-LayoutPartitions $num | Format-Table PartitionNumber,DriveLetter,Size,Type | Out-Host } catch {Write-Warning $_.Exception.Message}
 }
}
function Complete-ProtectedLayout([int]$num) {
 $id=Get-PhysicalUSB $num
 $parts=@(Get-LayoutPartitions $num)
 if ($parts.Count -ne 1 -or ($parts[0] | Get-Volume -ErrorAction Stop).FileSystem -ne 'FAT32' -or $id.Disk.LargestFreeExtent -lt 32MB) {throw 'Se requiere una sola FAT32 valida y espacio libre de al menos 32 MiB.'}
 if (!(Ask 'Crear y formatear SOLO una particion nueva NTFS en el espacio libre y protegerla?')) {Write-Host 'Cancelado.'; return}
 Add-ProtectedNTFS $id
}
function Protect-ExistingNTFS([int]$num) {
 $id=Get-PhysicalUSB $num
 $candidates=@(Get-LayoutPartitions $num | Where-Object { $_.DriveLetter -and ($_ | Get-Volume -ErrorAction SilentlyContinue).FileSystem -eq 'NTFS' })
 if (!$candidates.Count) {throw 'No hay particion NTFS con letra en este disco. Usa opcion 2 si hay espacio libre.'}
 $p=$candidates[0]
 if ($candidates.Count -gt 1) {
  $candidates | Format-Table PartitionNumber,DriveLetter,Size | Out-Host
  $n=0
  if (![int]::TryParse((Read-Host 'Numero de particion NTFS'),[ref]$n)) {throw 'Numero invalido.'}
  $selectedParts=@($candidates | Where-Object PartitionNumber -eq $n)
  if ($selectedParts.Count -ne 1) {throw 'Particion no valida.'}; $p=$selectedParts[0]
 }
 $path=$p.DriveLetter+':\'
 $items=@(Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop | Where-Object Name -notin 'System Volume Information','$RECYCLE.BIN')
 if (@($items | Where-Object { $_.Name -ne 'DATOS' -or !$_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) }).Count) {throw 'Raiz contiene otros archivos o enlaces. Respalda y mueve manualmente los datos antes de proteger.'}
 $folder=Join-Path $path 'DATOS'
 if ((Test-Path -LiteralPath $folder) -and @(Get-ChildItem -LiteralPath $folder -Force -ErrorAction Stop).Count) {throw 'DATOS contiene archivos. No se cambiaran sus permisos sin respaldo; usa una carpeta DATOS vacia.'}
 if (!(Ask "Aplicar o restaurar ACL en $path y DATOS sin formatear?")) {Write-Host 'Cancelado.'; return}
 $null=Assert-PhysicalUSB $id
 $current=Get-Partition -DriveLetter $p.DriveLetter -ErrorAction Stop
 if ($current.DiskNumber -ne $num -or $current.PartitionNumber -ne $p.PartitionNumber -or ($current | Get-Volume).FileSystem -ne 'NTFS') {throw 'La particion cambio.'}
 Set-ProtectedRoot $path
 Write-Host "Proteccion NTFS aplicada en $path. FAT32 no se modifica." -ForegroundColor Green
}
function Protect-Root {
 if ($chosen.Letter) {Assert-Target}
 Write-Host '1. Formatear USB + crear FAT32/NTFS + proteger raiz NTFS (BORRA TODO)'
 Write-Host '2. Completar particion NTFS usando espacio libre (sin borrar FAT32)'
 Write-Host '3. Detectar y proteger raiz NTFS existente (vacia o DATOS vacia)'
 Write-Host '0. Volver'
 switch (Read-Host 'Opcion') {
 '1' {New-ProtectedLayout $chosen.Disk}
 '2' {Complete-ProtectedLayout $chosen.Disk}
 '3' {Protect-ExistingNTFS $chosen.Disk}
 }
}
function Set-ProtectedRoot([string]$path) {
 $folder=Join-Path $path 'DATOS'
 New-Item -ItemType Directory -Path $folder -Force -ErrorAction Stop | Out-Null
 $admin=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
 $system=[Security.Principal.SecurityIdentifier]::new('S-1-5-18')
 $users=[Security.Principal.SecurityIdentifier]::new('S-1-5-11')
 foreach ($entry in @(@{Path=$folder;Rights='Modify'},@{Path=$path;Rights='ReadAndExecute'})) {
  $acl=[Security.AccessControl.DirectorySecurity]::new()
  $acl.SetOwner($admin); $acl.SetAccessRuleProtection($true,$false)
  foreach ($sid in @($admin,$system,$users)) {
   $rights=if ($sid -eq $users) {$entry.Rights} else {'FullControl'}
   $inherit=if ($entry.Path -eq $path) {'None'} else {'ContainerInherit,ObjectInherit'}
   $rule=[Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]$rights,[Security.AccessControl.InheritanceFlags]$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)
   $acl.AddAccessRule($rule)
  }
  Set-Acl -LiteralPath $entry.Path -AclObject $acl
  $check=Get-Acl -LiteralPath $entry.Path -ErrorAction Stop
  if (!$check.AreAccessRulesProtected) {throw ('No se verifico la proteccion ACL en '+$entry.Path)}
  $check | Format-List Path,Owner,AccessToString,AreAccessRulesProtected | Out-Host
 }
 Write-Warning 'ACL aplicada. Administradores, SYSTEM y malware elevado pueden modificar la raiz. No es inmunidad antivirus.'
}
function Show-USBThreats {
 Assert-Target
 $prefix='^(?:file|containerfile):_?'+[regex]::Escape($root)
 $hits=@(Get-MpThreatDetection | Where-Object { @($_.Resources | Where-Object { $_ -match $prefix }).Count -gt 0 })
 if (!$hits.Count) { Write-Host 'No hay detecciones de archivo asociadas a esta letra en el historial. No certifica ausencia de malware.'; return }
 $hits | Format-List ThreatID,Resources,ActionSuccess,ThreatStatusErrorCode,InitialDetectionTime
 Write-Host 'El historial puede incluir detecciones anteriores de otra memoria con la misma letra.'
}
function Clean-USBAdvanced {
 Assert-Target
 Write-Host "Limpieza dirigida a $root; no ejecuta remediacion global ni reinicia Windows."
 Write-Warning 'Defender mantiene su proteccion normal del sistema. El analisis usa el mismo motor antivirus, no uno independiente.'
 Write-Warning 'Si hay bloqueos, errores de E/S o solo lectura, prioriza rescate de archivos. No desactives Defender.'
 do {
  Write-Host '1. Analisis dirigido con remediacion de Defender (firmas locales, sin Internet si se desea)'
  Write-Host '2. Revisar detecciones y errores asociados a la USB'
  Write-Host '3. Segunda opinion: Safety Scanner, examen personalizado manual'
  Write-Host '0. Volver'
  $cleanChoice=Read-Host 'Opcion'
  switch ($cleanChoice) {
   '1' { Run-Step 'Remediacion USB' {
    Assert-Target
    if (!(Get-MpComputerStatus).AntivirusEnabled) {throw 'Defender no activo.'}
    $disk=Get-Disk -Number $chosen.Disk
    if ($disk.IsReadOnly -or (Get-Partition -DriveLetter $chosen.Letter).IsReadOnly) {throw 'USB solo lectura; no se puede limpiar. Rescata datos primero.'}
    if (!(Ask "Analizar y permitir remediacion automatica de amenazas detectadas en $root?")) {return}
    $base=Join-Path $env:ProgramData 'Microsoft\Windows Defender\Platform'
    $exe=Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | ForEach-Object {Join-Path $_.FullName 'MpCmdRun.exe'} | Where-Object {Test-Path -LiteralPath $_ -PathType Leaf} | Select-Object -First 1
    if (!$exe) {$exe=Join-Path $env:ProgramFiles 'Windows Defender\MpCmdRun.exe'}
    if (!(Test-Path -LiteralPath $exe -PathType Leaf)) {throw 'MpCmdRun.exe no encontrado.'}
    $sig=Get-AuthenticodeSignature -FilePath $exe
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {throw 'No se pudo validar la firma de Microsoft del motor.'}
    Assert-Target
    & $exe -Scan -ScanType 3 -File ($root+'.')
    $rc=$LASTEXITCODE
    Write-Host "Codigo del motor: $rc. 0: sin detecciones o remediadas; 2: amenaza no remediada, accion pendiente o error."
    Show-USBThreats
    if ($rc -ne 0) {Write-Warning 'No se confirma limpieza. Consulta historial; usa un equipo limpio para segunda opinion.'}
   } }
   '2' {Run-Step 'Historial USB' {Show-USBThreats}}
   '3' {Assert-Target; Write-Warning "En Safety Scanner selecciona examen personalizado y $root. Puede incluir examen rapido del sistema; no garantiza aislamiento exclusivo. Para aislamiento usa otro equipo de confianza. No se ejecuta automaticamente."; if (Ask 'Abrir pagina oficial de descarga?') {Start-Process 'https://learn.microsoft.com/en-us/defender-endpoint/safety-scanner-download'}}
  }
 } while ($cleanChoice -ne '0')
}

function Repair-USB {
 Assert-Target
 $num=[int]$chosen.Disk
 $d=Get-Disk -Number $num
 $c=Get-CimInstance Win32_DiskDrive -Filter "Index=$num"
 $d | Format-List Number,FriendlyName,SerialNumber,Size,LogicalSectorSize,HealthStatus,OperationalStatus,IsReadOnly
 $c | Format-List Model,PNPDeviceID,FirmwareRevision,SerialNumber
 Write-Host '=== Eventos de almacenamiento (ultimos 7 dias) ==='
 $events=@(); $logOK=$true
 try { $events=@(Get-WinEvent -FilterHashtable @{LogName='System';StartTime=(Get-Date).AddDays(-7);Id=7,11,51,55,129,153,157} -ErrorAction Stop) } catch { if ($_.FullyQualifiedErrorId -notmatch 'NoMatchingEventsFound') {$logOK=$false; Write-Warning $_.Exception.Message} }
 # Historical disk numbers can be reused. Match explicit disk references, not arbitrary numbers.
 $diskPattern='(?i)(?:Harddisk'+$num+'(?!\d)|(?:disk|disco)\s+'+$num+'(?!\d))'
 $related=@($events | Where-Object { $_.ProviderName -eq 'disk' -and $_.Message -match $diskPattern })
 $uncertain=@($events | Where-Object { $_.Id -in 55,129 -or ($_.ProviderName -ne 'disk' -and $_.Message -match $diskPattern) })
 $related | Select-Object -First 30 | Format-List TimeCreated,Id,Message
 if ($uncertain.Count) { Write-Warning 'Eventos de volumen/controlador sin atribucion fisica confirmada:'; $uncertain | Select-Object -First 10 | Format-List TimeCreated,ProviderName,Id,Message }
 Write-Warning 'El numero de disco puede haberse reutilizado. Confirma fechas y dispositivo; eventos historicos no prueban un fallo de esta USB.'
 $lbas=@(foreach ($e in $related) { if ($e.Id -eq 153 -and $e.Message -match '(?i)0x([0-9a-f]+)') { try { $lba=[Convert]::ToUInt64($Matches[1],16); if ($d.LogicalSectorSize -gt 0 -and $lba -lt ($d.Size/$d.LogicalSectorSize)) { [pscustomobject]@{LBA=$lba;GiB=[math]::Round(([decimal]$lba*$d.LogicalSectorSize)/1GB,4)} } else {Write-Warning 'LBA fuera de la capacidad actual; posible evento de otro disco.'} } catch {Write-Warning 'No se pudo interpretar LBA.'} } })
 if ($lbas.Count) { $lbas | Group-Object LBA | ForEach-Object { [pscustomobject]@{LBA=$_.Name;GiB=$_.Group[0].GiB;Reintentos=$_.Count} } | Format-Table -AutoSize }
 $media=@($related | Where-Object Id -eq 7).Count -gt 0 -or @($lbas | Group-Object LBA | Where-Object Count -gt 1).Count -gt 0
 $io=@($related | Where-Object {$_.Id -in 7,11,51,153,157}).Count -gt 0
 $unstable=$io -or $d.HealthStatus -ne 'Healthy' -or $d.IsReadOnly -or -not $logOK
 if ($unstable -or $uncertain.Count) { Write-Warning 'Respalda primero (opcion 6). Prueba otro puerto directo y otro equipo limpio. No ejecutar CHKDSK intensivo si se congela.' }
 if ($io -or $media -or $d.HealthStatus -ne 'Healthy' -or $d.IsReadOnly) {
  if ($media) { Write-Warning 'Posible problema de bloques logicos. La reasignacion NAND solo puede realizarla el controlador con herramienta compatible.' }
  else { Write-Warning 'Posible fallo de E/S, conexion o controlador; no demuestra dano NAND.' }
  if (Ask 'Ya respaldaste todo y quieres evaluar mantenimiento asistido del controlador / reasignacion?') {
   Write-Host 'Usa exclusivamente una utilidad oficial compatible con controlador, revision y NAND. VID/PID o PNP no bastan para confirmar compatibilidad.'
   Write-Host 'MPTool puede borrar todo, cambiar capacidad o inutilizar la USB. Desconecta otros discos USB y verifica el objetivo en la utilidad.'
   if ($media) { Write-Host 'Si la utilidad soporta escaneo NAND y gestion de bloques malos, consulta su procedimiento oficial; no se ejecutan comandos genericos de firmware.' }
   Write-Host 'Si solo hay fallos de conexion, prueba primero reconectar de forma segura; no reflashear por un evento aislado.'
   if (Ask 'Guardar ficha del dispositivo para consultar al fabricante?') {
    $report=Join-Path $env:TEMP ('RoboCopyClean_USB_'+(Get-Date -Format yyyyMMdd_HHmmss)+'.txt')
    @($d | Format-List * | Out-String; $c | Format-List Model,PNPDeviceID,FirmwareRevision,SerialNumber | Out-String; $related | Format-List TimeCreated,Id,Message | Out-String) | Set-Content -LiteralPath $report -Encoding UTF8
    Write-Host "Ficha: $report"
   }
   Write-Host 'No se ejecuta MPTool automaticamente: requiere identificar y verificar la herramienta del fabricante fuera del BAT.'
  }
 }
 if ($unstable) { Write-Warning 'CHKDSK omitido por riesgo de E/S o diagnostico incompleto. Regresa tras respaldar y comprobar estabilidad.'; return }
 if (Ask 'Unidad estable? Ejecutar CHKDSK sin reparar') { Assert-Target; & chkdsk.exe $vol; Write-Host "Codigo CHKDSK: $LASTEXITCODE" }
 if (Ask 'Ya respaldaste y deseas reparar sistema de archivos con CHKDSK /F?') { Assert-Target; & chkdsk.exe $vol /F; Write-Host "Codigo CHKDSK: $LASTEXITCODE" }
 Write-Host 'Diagnostico terminado. No se confirma reparacion fisica.'
}

# File validation is read-only until the explicit deletion confirmation.
function Get-TrustedLocalTool([string]$name) {
 $cmd=Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
 if (!$cmd) {return}
 $path=$cmd.Source
 try {
  $letter=[IO.Path]::GetPathRoot($path).Substring(0,1)
  $disk=Get-Partition -DriveLetter $letter -ErrorAction Stop | Get-Disk -ErrorAction Stop
  if ($disk.BusType -ne 'USB' -and $disk.Number -ne $chosen.Disk -and (New-Object IO.DriveInfo($letter)).DriveType -eq 'Fixed') {return $path}
 } catch {}
}
function Test-CheckPath([string]$path) {
 Assert-Target
 $full=[IO.Path]::GetFullPath($path)
 if (!$full.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -or $full -eq $root) {throw 'Ruta fuera de USB.'}
 $p=$full
 while ($p -and $p -ne $root) {
  $i=Get-Item -LiteralPath $p -Force -ErrorAction Stop
  if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Enlace omitido.'}
  $p=[IO.Path]::GetDirectoryName($p)
  if ($p -and $p.TrimEnd('\') -eq $root.TrimEnd('\')) {break}
 }
}
function Verify-USBFiles {
 Assert-Target
 Write-Warning 'Lectura completa: puede tardar. Si la USB se congela o tiene errores de E/S, rescata primero (opcion 6). No se ejecutan archivos de la USB.'
 if (!(Ask 'Iniciar verificacion de todos los archivos de la unidad seleccionada?')) {return}
 $ff=Get-TrustedLocalTool 'ffmpeg.exe'; $qp=Get-TrustedLocalTool 'qpdf.exe'
 if (!$ff) {Write-Warning 'FFmpeg no disponible en disco interno/PATH. Audio y video solo tendran prueba de lectura.'}
 if (!$qp) {Write-Warning 'qpdf no disponible en disco interno/PATH. PDF solo tendra prueba de lectura.'}
 Add-Type -AssemblyName System.IO.Compression
 Add-Type -AssemblyName System.IO.Compression.FileSystem
 Add-Type -AssemblyName System.Drawing
 $media=@('.mp3','.wav','.flac','.aac','.m4a','.ogg','.opus','.wma','.mp4','.avi','.mkv','.mov','.wmv','.mpeg','.mpg','.webm','.m4v')
 $images=@('.jpg','.jpeg','.png','.bmp','.gif','.tif','.tiff')
 $archives=@('.zip','.docx','.xlsx','.pptx','.docm','.xlsm','.pptm','.odt','.ods','.odp','.epub')
 $required=@{'.docx'='word/document.xml';'.docm'='word/document.xml';'.xlsx'='xl/workbook.xml';'.xlsm'='xl/workbook.xml';'.pptx'='ppt/presentation.xml';'.pptm'='ppt/presentation.xml';'.odt'='content.xml';'.ods'='content.xml';'.odp'='content.xml';'.epub'='META-INF/container.xml'}
 $queue=New-Object 'System.Collections.Generic.Queue[string]'; $queue.Enqueue($root)
 $rows=New-Object 'System.Collections.Generic.List[object]'
 $buf=New-Object byte[] (1MB); $ioFailures=0; $abort=$false
 $report=Join-Path $env:TEMP ('RoboCopyClean_Verificacion_'+(Get-Date -Format yyyyMMdd_HHmmss)+'.csv')
 while ($queue.Count -gt 0 -and !$abort) {
  Assert-Target; $dir=$queue.Dequeue()
  try {if ($dir -ne $root) {Test-CheckPath $dir}; $entries=@(Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)} catch {Write-Warning "Directorio omitido: $dir : $($_.Exception.Message)"; $rows.Add([pscustomobject]@{Ruta=$dir;Estado='OMITIDO';Detalle=$_.Exception.Message;Bytes=0;FechaUTC=''}); continue}
  foreach ($item in $entries) {
   if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {continue}
   if ($item.PSIsContainer) {if ($item.Name -notin 'System Volume Information','$RECYCLE.BIN','RECYCLER','RECYCLED') {$queue.Enqueue($item.FullName)}; continue}
   Assert-Target
   $status='LECTURA_OK'; $detail='Lectura completa; formato no validado'; $ext=$item.Extension.ToLowerInvariant(); $fs=$null
   Write-Host ('[{0}] {1}' -f ($rows.Count+1),$item.FullName)
   try {
    Test-CheckPath $item.FullName
    $fs=[IO.File]::Open($item.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    $read=[long]0; while (($n=$fs.Read($buf,0,$buf.Length)) -gt 0) {$read+=$n}
    if ($read -ne $item.Length) {throw 'Longitud leida distinta a la esperada.'}
    $ioFailures=0
   } catch {$status='ILEGIBLE'; $detail=$_.Exception.Message; $ioFailures++} finally {if ($fs) {$fs.Dispose()}}
   if ($status -eq 'LECTURA_OK') {
    if ($item.Length -eq 0) {$status='VACIO'; $detail='0 bytes; puede ser intencional'}
    elseif ($ext -in $archives) {
     $zip=$null
     try {
      $zip=[IO.Compression.ZipFile]::OpenRead($item.FullName)
      if ($required.ContainsKey($ext) -and !$zip.GetEntry($required[$ext])) {$status='DANADO'; $detail='Falta componente obligatorio del contenedor'}
      else {
       $total=[decimal]0
       foreach ($entry in $zip.Entries) {$total+=$entry.Length}
       if ($total -gt 20GB -or $total -gt ([decimal]$item.Length*1000+100MB)) {$status='REVISAR'; $detail='Expansion excesiva; comprobacion interna omitida'}
       else {
        foreach ($entry in $zip.Entries) {
         $stream=$entry.Open(); try {$count=[long]0; while (($n=$stream.Read($buf,0,$buf.Length)) -gt 0) {$count+=$n; if ($count -gt $entry.Length) {throw 'Longitud ZIP inconsistente'}}; if ($count -ne $entry.Length) {throw 'Longitud ZIP inconsistente'}} finally {$stream.Dispose()}
        }
        $status='VALIDADO'; $detail='Contenedor ZIP y lectura de entradas correctos; no garantiza semantica ni CRC'
       }
      }
     } catch {$status='REVISAR'; $detail='Contenedor invalido, cifrado o no compatible: '+$_.Exception.Message} finally {if ($zip) {$zip.Dispose()}}
    } elseif ($ext -in $media -and $ff) {
     # Do not allow external network/file protocols or playlists supplied by the input.
     $fmt=switch ($ext) {'.mp3'{'mp3'} '.wav'{'wav'} '.flac'{'flac'} '.aac'{'aac'} {$_ -in '.m4a','.mp4','.mov','.m4v'} {'mov'} {$_ -in '.ogg','.opus'} {'ogg'} {$_ -in '.wma','.wmv'} {'asf'} '.avi'{'avi'} {$_ -in '.mkv','.webm'} {'matroska'} {$_ -in '.mpeg','.mpg'} {'mpeg'} }
     if ($fmt) {
      $psi=New-Object Diagnostics.ProcessStartInfo; $psi.FileName=$ff; $psi.UseShellExecute=$false; $psi.CreateNoWindow=$true; $psi.RedirectStandardError=$true
      $psi.Arguments='-nostdin -v error -xerror -err_detect explode -protocol_whitelist file -f '+$fmt+' -i "'+$item.FullName+'" -map 0:a? -map 0:v? -f null NUL'
      $proc=$null
      try {$proc=[Diagnostics.Process]::Start($psi); $task=$proc.StandardError.ReadToEndAsync(); if (!$proc.WaitForExit(300000)) {$proc.Kill(); $status='REVISAR'; $detail='Tiempo limite de decodificacion (5 min)'} else {$err=$task.GetAwaiter().GetResult(); if ($proc.ExitCode -eq 0 -and !$err.Trim()) {$status='VALIDADO'; $detail='Decodificacion audio/video sin errores detectados'} elseif ($err -match '(?i)invalid data|corrupt|error while decoding|invalid frame|truncated|moov atom not found|invalid packet|header missing') {$status='DANADO'; $detail=$err} else {$status='REVISAR'; $detail='FFmpeg: '+$err}}} catch {$status='REVISAR'; $detail=$_.Exception.Message} finally {if ($proc) {$proc.Dispose()}}
     }
    } elseif ($ext -in $images) {
     $im=$null; $bitmap=$null
     try {$im=[Drawing.Image]::FromFile($item.FullName,$false); if ([long]$im.Width*$im.Height -gt 40000000) {$status='REVISAR'; $detail='Imagen demasiado grande para prueba segura'} else {$bitmap=New-Object Drawing.Bitmap($im); $status='VALIDADO'; $detail='Imagen decodificada (primer cuadro; no garantiza todas las paginas)'}} catch {$status='REVISAR'; $detail='Imagen no decodificable o no compatible: '+$_.Exception.Message} finally {if ($bitmap) {$bitmap.Dispose()}; if ($im) {$im.Dispose()}}
    } elseif ($ext -eq '.pdf' -and $qp) {
     $old=$ErrorActionPreference; try {$ErrorActionPreference='Continue'; $output=(& $qp --check $item.FullName 2>&1 | Out-String); $rc=$LASTEXITCODE; if ($rc -eq 0) {$status='VALIDADO'; $detail='Estructura PDF comprobada'} elseif ($rc -eq 2 -and $output -match '(?i)damaged|unable to find trailer|not a PDF|unexpected EOF' -and $output -notmatch '(?i)password|encrypted') {$status='DANADO'; $detail=$output} else {$status='REVISAR'; $detail=$output}} finally {$ErrorActionPreference=$old}
    } elseif ($ext -eq '.xml') {
     $reader=$null; try {$settings=New-Object Xml.XmlReaderSettings; $settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit; $settings.XmlResolver=$null; $reader=[Xml.XmlReader]::Create($item.FullName,$settings); while ($reader.Read()) {}; $status='VALIDADO'; $detail='XML bien formado'} catch {$status='REVISAR'; $detail='XML invalido o DTD no permitido: '+$_.Exception.Message} finally {if ($reader) {$reader.Dispose()}}
    }
   }
   $rows.Add([pscustomobject]@{Ruta=$item.FullName;Estado=$status;Detalle=($detail -replace '[\r\n]+',' ');Bytes=$item.Length;FechaUTC=$item.LastWriteTimeUtc.Ticks})
   if ($status -in 'DANADO','REVISAR','ILEGIBLE','VACIO') {Write-Warning "$status : $($item.FullName)"}
   if ($ioFailures -ge 3) {Write-Warning 'Tres fallos de lectura consecutivos. Analisis detenido para proteger el dispositivo.'; $abort=$true; break}
  }
 }
 $rows | Export-Csv -LiteralPath $report -NoTypeInformation -Encoding UTF8
 $rows | Group-Object Estado | Select-Object Name,Count | Format-Table -AutoSize
 Write-Host "Informe: $report"
 if ($abort) {Write-Warning 'Analisis incompleto. No se permite borrar; rescata primero.'; return}
 $bad=@($rows | Where-Object Estado -eq 'DANADO')
 if (!$bad.Count) {Write-Host 'No se encontraron danos estructurales concluyentes. Revisa los estados REVISAR, ILEGIBLE y VACIO; no se borran automaticamente.'; return}
 $bad | Select-Object Ruta,Detalle | Format-Table -Wrap
 Write-Warning 'Solo se ofrecen archivos DANADO. La eliminacion es permanente. Puede haber falsos positivos; conserva respaldo.'
 if (!(Ask "Eliminar permanentemente los $($bad.Count) archivos marcados DANADO?")) {Write-Host 'No se elimino ningun archivo.'; return}
 $deleted=0; $failed=0
 foreach ($row in $bad) {
  Assert-Target
  try {Test-CheckPath $row.Ruta; $current=Get-Item -LiteralPath $row.Ruta -Force; if ($current.PSIsContainer -or $current.Length -ne $row.Bytes -or $current.LastWriteTimeUtc.Ticks -ne $row.FechaUTC) {throw 'Archivo cambio desde el analisis'}; Remove-Item -LiteralPath $row.Ruta -Force -ErrorAction Stop; $deleted++; Add-Content -LiteralPath ($report+'.acciones.txt') -Value ('ELIMINADO '+$row.Ruta) -Encoding UTF8} catch {$failed++; Write-Warning $_.Exception.Message; Add-Content -LiteralPath ($report+'.acciones.txt') -Value ('ERROR '+$row.Ruta+' '+$_.Exception.Message) -Encoding UTF8}
 }
 Write-Host "Eliminados: $deleted | Fallos: $failed"
}

function USB-Menu {
 $usb=@(Get-USBVolumes)
 $usb+=@(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsBoot -and -not $_.IsSystem -and $_.Number -notin @($usb | ForEach-Object {$_.Disk}) } | ForEach-Object { [pscustomobject]@{Letter='';Disk=$_.Number;Label=$_.FriendlyName;Size=[math]::Round($_.Size/1GB,2);FS='Sin letra'} })
 if (!$usb.Count) { Write-Warning 'No hay USB con letra asignada.'; return }
 for ($i=0;$i -lt $usb.Count;$i++) { $u=$usb[$i]; Write-Host ("{0}. {1}: {2} {3} GB {4} disco {5}" -f ($i+1),$u.Letter,$u.Label,$u.Size,$u.FS,$u.Disk) }
 $n=1
 if ($usb.Count -gt 1) { if (-not [int]::TryParse((Read-Host 'Unidad (0 cancela)'),[ref]$n) -or $n -lt 1 -or $n -gt $usb.Count) { return } }
 $chosen=$usb[$n-1]; if (!$chosen.Letter) { Write-Host 'Disco sin letra. Solo opcion 7 disponible.'; if ((Read-Host '7. Proteger raiz USB / 0. Regresar') -eq '7') {Run-Step 'Proteccion' {Protect-Root}; [void](Read-Host 'Presiona ENTER para regresar')}; return }; $root=$chosen.Letter+':\'; $vol=$chosen.Letter+':'
 $diskId=(Get-Disk -Number $chosen.Disk).UniqueId
 if ([string]::IsNullOrWhiteSpace($diskId)) { throw 'No se pudo identificar el disco de manera segura.' }
 $log=Join-Path $env:TEMP ('USB_v7_1_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'.txt')
 Start-Transcript -Path $log | Out-Null
 try {
 do {
 Write-Host "`nUSB $root | $($chosen.FS) | $($chosen.Size) GB" -ForegroundColor Cyan
 Write-Host '1. Mostrar archivos ocultos'
 Write-Host '2. Analisis de virus y malware'
 Write-Host '3. Limpieza avanzada de virus y malware USB'
 Write-Host '4. Reparacion de memoria USB'
 Write-Host '5. Quitar proteccion solo lectura'
 Write-Host '6. Rescate de archivos (Normal / Avanzado)'
 Write-Host '7. Proteger raiz USB'
 Write-Host '8. Verificacion de archivos corruptos o danados'
 Write-Host '0. Regresar'
 $op=Read-Host 'Opcion'
 switch ($op) {
 '1' { Run-Step 'Mostrar archivos' { Assert-Target; & cmd.exe /d /c "dir $root /a"; if (Ask 'Restaurar atributos oculto y sistema? No usar en unidades inestables') { Assert-Target; Restore-UserAttributes } } }
 '2' { Run-Step 'Analisis' { Assert-Target; if (!(Get-MpComputerStatus).AntivirusEnabled) { throw 'Defender no activo.' }; if (Ask 'Actualizar firmas (requiere Internet)') { Run-Step 'Firmas' { Update-MpSignature } }; Assert-Target; Start-MpScan -ScanType CustomScan -ScanPath $root; Show-USBThreats } }
 '3' { Run-Step 'Limpieza avanzada USB' { Clean-USBAdvanced } }
 '4' { Run-Step 'Reparacion avanzada USB' { Repair-USB } }
 '5' { Run-Step 'Solo lectura' { Assert-Target; if (Ask 'Quitar solo lectura del disco USB completo') { Set-Disk -Number $chosen.Disk -IsReadOnly $false }; Get-Disk -Number $chosen.Disk | Format-List IsReadOnly,HealthStatus,OperationalStatus } }
 '6' { Run-Step 'Rescate' { Rescue-USB } }
 '8' { Run-Step 'Verificacion de archivos' { Verify-USBFiles } }
 '7' { Run-Step 'Proteccion' { Protect-Root }; Write-Host 'Fin de opcion 7. Revisa el resultado anterior.'; [void](Read-Host 'Presiona ENTER para regresar y volver a detectar las USB'); break }
 }
 } while ($op -notin '0','7')
 } finally { Stop-Transcript | Out-Null; Write-Host "Informe: $log" }
}
do {
 Write-Host "`nRoboCopy Clean v7.1 Beta" -ForegroundColor Cyan
 Write-Host 'Desarrolladores: AngellCharly y Mercy (asistente IA)' -ForegroundColor Gray
 Write-Host '1. Windows'; Write-Host '2. USB'; Write-Host '0. Salir'
 $mode=Read-Host 'Modo'
 switch ($mode) { '1' { Run-Step 'Windows' { Windows-Diagnostic } }; '2' { Run-Step 'USB' { USB-Menu } } }
} while ($mode -ne '0')
