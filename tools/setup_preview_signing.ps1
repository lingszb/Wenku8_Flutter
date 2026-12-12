# Run once from Windows with JDK 17 and an authenticated GitHub CLI.
$ErrorActionPreference = 'Stop'
$repo = 'lingszb/Wenku8_Flutter'
$secret = 'ANDROID_DEBUG_KEYSTORE_BASE64'
$directory = Join-Path $HOME '.android'
$key = Join-Path $directory 'zhijian-ci-preview.jks'
Get-Command gh,keytool -ErrorAction Stop | Out-Null
$names = gh secret list --repo $repo --json name --jq '.[].name'
if ($LASTEXITCODE -ne 0) { throw 'GitHub CLI needs repository secret access.' }
if (@($names) -contains $secret) { throw 'Preview key already configured. Refusing to replace it.' }
if (!(Test-Path $directory)) { New-Item -ItemType Directory -Path $directory | Out-Null }
if (!(Test-Path $key)) {
    keytool -genkeypair -keystore $key -storetype JKS -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 3072 -validity 10000 -dname 'CN=Zhijian CI Preview,O=Zhijian,C=CN'
    if ($LASTEXITCODE -ne 0) { throw 'Preview key generation failed.' }
}
keytool -list -keystore $key -storepass android -alias androiddebugkey
if ($LASTEXITCODE -ne 0) { throw 'Invalid local preview key.' }
[Convert]::ToBase64String([IO.File]::ReadAllBytes($key)) | gh secret set $secret --repo $repo
if ($LASTEXITCODE -ne 0) { throw 'Preview secret upload failed. Keep the local key and retry.' }
Write-Host "Back up $key privately. Never commit this file."
gh workflow run android-apk.yml --repo $repo --ref master
if ($LASTEXITCODE -ne 0) { throw 'Secret configured. Start Android APK build on master manually.' }
