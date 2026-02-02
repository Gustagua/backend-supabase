#!/usr/bin/env pwsh
# setup-fcm-secrets.ps1 - Configurar FCM secrets en Supabase local

param(
    [string]$ServiceAccountPath = "C:\Users\Usuario\Documents\Gustagua\gustagua-gpg-firebase-adminsdk-fbsvc-b8a09458a2.json",
    [string]$ProjectId = "gustagua-gpg"
)

$ErrorActionPreference = "Stop"

Write-Host "=== SETUP FCM SECRETS ===" -ForegroundColor Cyan

# Pedir ruta si no se proporciona
if ([string]::IsNullOrEmpty($ServiceAccountPath)) {
    $ServiceAccountPath = Read-Host "Ruta al service-account.json"
}

if (-not (Test-Path $ServiceAccountPath)) {
    Write-Host "Error: Archivo no encontrado" -ForegroundColor Red
    exit 1
}

Write-Host "Cargando..." -ForegroundColor Yellow

try {
    $jsonContent = Get-Content $ServiceAccountPath -Raw
    $serviceAccount = $jsonContent | ConvertFrom-Json
    Write-Host "OK: Service account cargado" -ForegroundColor Green
} catch {
    Write-Host "Error: $_" -ForegroundColor Red
    exit 1
}

Write-Host "Configurando secrets..." -ForegroundColor Yellow

try {
    supabase secrets set FCM_PROJECT_ID=$ProjectId
    Write-Host "OK: FCM_PROJECT_ID" -ForegroundColor Green
} catch {
    Write-Host "Error: $_" -ForegroundColor Red
    exit 1
}

try {
    $jsonBytes = [System.Text.Encoding]::UTF8.GetBytes($jsonContent)
    $jsonBase64 = [Convert]::ToBase64String($jsonBytes)
    supabase secrets set FCM_SERVICE_ACCOUNT=$jsonBase64
    Write-Host "OK: FCM_SERVICE_ACCOUNT" -ForegroundColor Green
} catch {
    Write-Host "Error: $_" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "Reinicia Edge Functions:" -ForegroundColor Gray
Write-Host "  supabase functions serve" -ForegroundColor Cyan
Write-Host ""
Write-Host "=== LISTO ===" -ForegroundColor Green
