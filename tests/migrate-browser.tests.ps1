# Browser migration safety gate tests
$migratePath = Join-Path $ScriptsDir 'migrate-browser.ps1'
Assert-Throws { & $migratePath -Action RemoveOld -OldBrowser Chrome } 'MigrateBrowser: RemoveOld refused without -ConfirmMigrationComplete' 'REMOVAL_REFUSED'
