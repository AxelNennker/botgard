<#
.SYNOPSIS
    Builds and runs the BotGard sample application in Docker on Windows.

.DESCRIPTION
    Automates prerequisite validation, Docker image building, database migrations,
    demo data population, admin superuser creation, and container health checks.

.PARAMETER Port
    Host port to bind (default: 8000).

.PARAMETER User
    Django admin username (default: admin).

.PARAMETER Password
    Django admin password (default: admin12345).

.PARAMETER Email
    Django admin email (default: admin@example.com).

.PARAMETER Detach
    Run container in background and exit once healthy.

.PARAMETER Build
    Force rebuild of the Docker image.

.PARAMETER Reset
    Remove existing container and re-initialize the database from scratch.

.PARAMETER NoDemo
    Skip loading sample/demo data.

.PARAMETER Open
    Automatically open default browser at http://localhost:<port>/admin/ once ready.

.PARAMETER Stop
    Stop and remove the running BotGard container.

.PARAMETER Status
    Show current container status and URL.

.PARAMETER Logs
    Tail and follow container logs.

.EXAMPLE
    .\run-docker.ps1
    Starts BotGard, initializes demo data, creates admin user, and streams logs.

.EXAMPLE
    .\run-docker.ps1 -Detach -Open
    Runs BotGard in the background and opens the admin interface in the browser.

.EXAMPLE
    .\run-docker.ps1 -Port 8080 -Password "secret123"
    Starts BotGard on custom port 8080 with a custom admin password.

.EXAMPLE
    .\run-docker.ps1 -Stop
    Stops the running container.
#>

[CmdletBinding()]
param(
    [Alias("p")]
    [int]$Port = $(if ($env:HOST_PORT) { [int]$env:HOST_PORT } else { 8000 }),

    [Alias("u")]
    [string]$User = $(if ($env:ADMIN_USER) { $env:ADMIN_USER } else { "admin" }),

    [Alias("w")]
    [string]$Password = $(if ($env:ADMIN_PASSWORD) { $env:ADMIN_PASSWORD } else { "admin12345" }),

    [Alias("e")]
    [string]$Email = $(if ($env:ADMIN_EMAIL) { $env:ADMIN_EMAIL } else { "admin@example.com" }),

    [Alias("d")]
    [switch]$Detach,

    [Alias("b")]
    [switch]$Build,

    [Alias("r")]
    [switch]$Reset,

    [switch]$NoDemo,

    [switch]$Open,

    [switch]$Stop,

    [switch]$Status,

    [switch]$Logs
)

$ErrorActionPreference = "Stop"

# Ensure execution from script directory
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ScriptDir

# Constants
$ImageName = if ($env:IMAGE_NAME) { $env:IMAGE_NAME } else { "botgard-dev" }
$ContainerName = if ($env:CONTAINER_NAME) { $env:CONTAINER_NAME } else { "botgard-app" }
$LoadDemo = if ($NoDemo -or $env:LOAD_DEMO_DATA -eq "0") { "0" } else { "1" }

function Write-Info    { Write-Host "==> " -ForegroundColor Cyan -NoNewline; Write-Host $args[0] }
function Write-Success { Write-Host "==> " -ForegroundColor Green -NoNewline; Write-Host $args[0] }
function Write-Warn    { Write-Host "[WARN] " -ForegroundColor Yellow -NoNewline; Write-Host $args[0] }
function Write-Err     { Write-Host "[ERROR] " -ForegroundColor Red -NoNewline; Write-Host $args[0] }

# ------------------------------------------------------------------------------
# Prerequisite checks
# ------------------------------------------------------------------------------
if (-not (Get-Command "docker" -ErrorAction SilentlyContinue)) {
    Write-Err "Docker command not found in PATH."
    Write-Host "Please install Docker Desktop for Windows: https://docs.docker.com/desktop/setup/install/windows-install/"
    exit 1
}

$null = docker info 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Err "Cannot connect to Docker daemon."
    Write-Host "Please ensure Docker Desktop is running and retry:"
    Write-Host "  .\run-docker.ps1"
    exit 1
}

# ------------------------------------------------------------------------------
# Subcommands: -Stop, -Logs, -Status
# ------------------------------------------------------------------------------
if ($Stop) {
    $null = docker inspect $ContainerName 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Info "Stopping and removing container '$ContainerName'..."
        docker rm -f $ContainerName | Out-Null
        Write-Success "Container '$ContainerName' stopped."
    } else {
        Write-Info "Container '$ContainerName' is not running."
    }
    exit 0
}

if ($Logs) {
    $null = docker inspect $ContainerName 2>&1
    if ($LASTEXITCODE -eq 0) {
        docker logs -f $ContainerName
    } else {
        Write-Err "Container '$ContainerName' does not exist. Run '.\run-docker.ps1' first."
        exit 1
    }
    exit 0
}

if ($Status) {
    $null = docker inspect $ContainerName 2>&1
    if ($LASTEXITCODE -eq 0) {
        $cStatus = docker inspect -f '{{.State.Status}}' $ContainerName
        Write-Host "Container:     $ContainerName"
        Write-Host "Status:        $cStatus"
        if ($cStatus -eq "running") {
            $ports = docker port $ContainerName
            Write-Host "Port Mappings: $ports"
            Write-Host "URL:           http://localhost:$Port/admin/" -ForegroundColor Green
        }
    } else {
        Write-Host "Container '$ContainerName' does not exist."
    }
    exit 0
}

# ------------------------------------------------------------------------------
# Port collision check
# ------------------------------------------------------------------------------
function Test-PortInUse([int]$checkPort) {
    try {
        $tcpClient = New-Object System.Net.Sockets.TcpClient
        $asyncResult = $tcpClient.BeginConnect("127.0.0.1", $checkPort, $null, $null)
        $waitSuccess = $asyncResult.AsyncWaitHandle.WaitOne(500, $false)
        if ($waitSuccess -and $tcpClient.Connected) {
            $tcpClient.EndConnect($asyncResult)
            $tcpClient.Close()
            return $true
        }
        $tcpClient.Close()
        return $false
    } catch {
        return $false
    }
}

# ------------------------------------------------------------------------------
# Container State Inspection
# ------------------------------------------------------------------------------
$ContainerExists = $false
$ContainerIsRunning = $false

$null = docker inspect $ContainerName 2>&1
if ($LASTEXITCODE -eq 0) {
    $ContainerExists = $true
    $cState = docker inspect -f '{{.State.Status}}' $ContainerName
    if ($cState -eq "running") {
        $ContainerIsRunning = $true
    }
}

if ($Reset -and $ContainerExists) {
    Write-Info "Removing existing container '$ContainerName' for fresh start..."
    docker rm -f $ContainerName | Out-Null
    $ContainerExists = $false
    $ContainerIsRunning = $false
} elseif ($ContainerExists) {
    $existingPort = docker inspect -f '{{with index .HostConfig.PortBindings "8000/tcp"}}{{with index . 0}}{{.HostPort}}{{end}}{{end}}' $ContainerName 2>$null
    if ($existingPort -and $existingPort -ne "$Port") {
        Write-Info "Container '$ContainerName' is bound to port $existingPort, but port $Port was requested. Recreating container..."
        docker rm -f $ContainerName | Out-Null
        $ContainerExists = $false
        $ContainerIsRunning = $false
    }
}

if (-not $ContainerIsRunning -and (Test-PortInUse $Port)) {
    Write-Err "Port $Port is already in use by another application."
    Write-Host "Specify a different port using: .\run-docker.ps1 -Port <port>"
    exit 1
}

# ------------------------------------------------------------------------------
# Build Docker image if needed
# ------------------------------------------------------------------------------
$ImageExists = $false
$null = docker image inspect $ImageName 2>&1
if ($LASTEXITCODE -eq 0) {
    $ImageExists = $true
}

if (-not $ImageExists -or $Build) {
    Write-Info "Building Docker image '$ImageName' (this may take a few minutes on first build)..."
    if ($ContainerExists -and $Build) {
        docker rm -f $ContainerName | Out-Null
        $ContainerExists = $false
        $ContainerIsRunning = $false
    }
    docker build -t $ImageName .
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Docker image build failed."
        exit 1
    }
    Write-Success "Image '$ImageName' built successfully."
}

# ------------------------------------------------------------------------------
# Start or Create Container
# ------------------------------------------------------------------------------
$ready = $false

if ($ContainerIsRunning) {
    Write-Info "Container '$ContainerName' is already running."
    try {
        $req = [System.Net.WebRequest]::Create("http://127.0.0.1:$Port/")
        $req.Timeout = 1000
        $req.Method = "HEAD"
        $resp = $req.GetResponse()
        $resp.Close()
        $ready = $true
    } catch [System.Net.WebException] {
        if ($_.Response) {
            $_.Response.Close()
            $ready = $true
        }
    } catch {
        # Not yet ready
    }
} elseif ($ContainerExists) {
    Write-Info "Starting existing container '$ContainerName'..."
    docker start $ContainerName | Out-Null
} else {
    Write-Info "Launching BotGard container '$ContainerName' on port $Port..."
    docker run -d `
        --name $ContainerName `
        -p "${Port}:8000" `
        -e GUNICORN_BIND="0.0.0.0:8000" `
        -e BOTGARD_LOAD_DEMO_DATA="$LoadDemo" `
        -e DJANGO_SUPERUSER_USERNAME="$User" `
        -e DJANGO_SUPERUSER_PASSWORD="$Password" `
        -e DJANGO_SUPERUSER_EMAIL="$Email" `
        $ImageName | Out-Null

    if ($LASTEXITCODE -ne 0) {
        Write-Err "Failed to start Docker container."
        exit 1
    }
}

# ------------------------------------------------------------------------------
# Health check polling
# ------------------------------------------------------------------------------
if ($ready) {
    Write-Success "BotGard is responsive on http://localhost:$Port/"
} else {
    Write-Info "Waiting for BotGard to initialize..."

    $maxAttempts = 240

    for ($i = 1; $i -le $maxAttempts; $i++) {
        $cState = docker inspect -f '{{.State.Status}}' $ContainerName 2>$null
        if ($cState -ne "running") {
            Write-Host ""
            Write-Err "Container '$ContainerName' exited unexpectedly with status '$cState'."
            Write-Host "--- Container Logs ---" -ForegroundColor Yellow
            docker logs --tail 40 $ContainerName
            exit 1
        }

        try {
            $req = [System.Net.WebRequest]::Create("http://127.0.0.1:$Port/")
            $req.Timeout = 1500
            $req.Method = "HEAD"
            $resp = $req.GetResponse()
            $resp.Close()
            $ready = $true
            break
        } catch [System.Net.WebException] {
            if ($_.Response) {
                $_.Response.Close()
                $ready = $true
                break
            }
        } catch {
            # Retry
        }

        Write-Host -NoNewline "."
        Start-Sleep -Seconds 1
    }
    Write-Host ""

    if (-not $ready) {
        Write-Err "Timed out waiting for BotGard to respond at http://localhost:$Port/"
        Write-Host "--- Container Logs ---" -ForegroundColor Yellow
        docker logs --tail 40 $ContainerName
        Write-Host ""
        Write-Warn "The container is still running and may need a bit more time to finish initialization on Windows."
        Write-Host "You can monitor progress with: docker logs -f $ContainerName"
        exit 1
    }
}

# ------------------------------------------------------------------------------
# Success Banner
# ------------------------------------------------------------------------------
$AppUrl = "http://localhost:$Port/admin/"

Write-Host ""
Write-Host "=================================================================" -ForegroundColor Green
Write-Host "  BotGard is up and running!" -ForegroundColor Green
Write-Host "=================================================================" -ForegroundColor Green
Write-Host "  Admin Panel:    $AppUrl" -ForegroundColor Cyan
Write-Host "  Username:       $User" -ForegroundColor Yellow
Write-Host "  Password:       $Password" -ForegroundColor Yellow
Write-Host "=================================================================" -ForegroundColor Green
Write-Host "  Useful Commands:"
Write-Host "    View live logs:   .\run-docker.ps1 -Logs   (or docker logs -f $ContainerName)"
Write-Host "    Container status: .\run-docker.ps1 -Status"
Write-Host "    Stop container:   .\run-docker.ps1 -Stop"
Write-Host "    Rebuild image:    .\run-docker.ps1 -Build"
Write-Host "    Reset database:   .\run-docker.ps1 -Reset"
Write-Host "=================================================================" -ForegroundColor Green
Write-Host ""

if ($Open) {
    Start-Process $AppUrl
}

# ------------------------------------------------------------------------------
# Detach or Stream Logs
# ------------------------------------------------------------------------------
if ($Detach) {
    Write-Success "Running in background (detached mode)."
    exit 0
}

Write-Host "Streaming container logs (Press Ctrl+C to stop)..." -ForegroundColor Cyan
docker logs -f $ContainerName
