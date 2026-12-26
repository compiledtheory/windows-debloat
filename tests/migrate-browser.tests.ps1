# Browser migration safety gate & ownership tests
$migratePath = Join-Path $ScriptsDir 'migrate-browser.ps1'
Assert-Throws { & $migratePath -Action RemoveOld -OldBrowser Chrome } 'MigrateBrowser: RemoveOld refused without -ConfirmMigrationComplete' 'REMOVAL_REFUSED'

Import-ScriptFunctions -Path $migratePath -Names @('Test-OwnedByBrowser')
$allowed = @('C:\Program Files\Google\Chrome', 'C:\Program Files (x86)\Google\Chrome')
Assert-True (Test-OwnedByBrowser '"C:\Program Files\Google\Chrome\Application\chrome.exe" --no-startup-window' $allowed) 'MigrateBrowser: Allows verified Chrome-owned Run command'
Assert-True (-not (Test-OwnedByBrowser 'C:\SomeOtherApp\ChromeHelper.exe' $allowed)) 'MigrateBrowser: Rejects unverified entry matching name only'
Assert-True (-not (Test-OwnedByBrowser '' $allowed)) 'MigrateBrowser: Rejects empty command text'
Assert-True (-not (Test-OwnedByBrowser 'C:\Users\bob\AppData\Local\Programs\Opera GX\launcher.exe' @('C:\Users\bob\AppData\Local\Programs\Opera'))) 'MigrateBrowser: Opera does not match Opera GX prefix'
