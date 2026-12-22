@echo off
rem PatientFlow - publish the browser version (web\) to Firebase Hosting
rem from this computer with Node.js. Double-click, or run in this folder.
rem   deploy-firebase.cmd          publish
rem   deploy-firebase.cmd --check  check Node.js, the Firebase tool and the
rem                                settings, without signing in or publishing
rem Only the program's pages are published. Patient data, passwords and
rem keys never go to Firebase Hosting. See FIREBASE_SETUP.md, Part C.
setlocal
cd /d "%~dp0"

where node >nul 2>nul
if errorlevel 1 (
  echo Node.js is not installed. Install the LTS version from https://nodejs.org and run this again.
  goto :fail
)
for /f "delims=" %%v in ('node --version') do echo Node.js %%v

rem The Firebase tool, at the tested version in package.json (no automatic major updates).
if not exist "node_modules\.bin\firebase.cmd" (
  echo Installing the Firebase tool, once...
  call npm install --no-audit --no-fund
  if errorlevel 1 goto :fail
)
call node_modules\.bin\firebase.cmd --version
if errorlevel 1 goto :fail

rem The Firebase project, asked once and kept in .firebaserc (not in git).
if not exist ".firebaserc" (
  if "%PF_PROJECT%"=="" set /p PF_PROJECT=Firebase project id, e.g. alnoor-hospital:
)
if not exist ".firebaserc" (
  echo %PF_PROJECT%| findstr /r /x "[a-z][a-z0-9-]*" >nul
  if errorlevel 1 (
    echo "%PF_PROJECT%" is not a project id: small letters, digits and - only. It is shown in the Firebase console, Project settings.
    goto :fail
  )
  > .firebaserc echo {"projects":{"default":"%PF_PROJECT%"}}
)
type .firebaserc
echo.

if /i "%~1"=="--check" (
  echo Check passed. Run deploy-firebase.cmd without --check to publish.
  goto :end
)

rem Signs in with the hospital's Google account in the browser (once per computer).
call node_modules\.bin\firebase.cmd login
if errorlevel 1 goto :fail
call node_modules\.bin\firebase.cmd deploy --only hosting
if errorlevel 1 goto :fail
echo.
echo Published. Open https://PROJECT-ID.web.app and allow that address in
echo Admin - Security Center - Other allowed web addresses (FIREBASE_SETUP.md, Part C).
goto :end

:fail
echo.
echo Not published.
if /i not "%~1"=="--check" pause
exit /b 1

:end
if /i not "%~1"=="--check" pause
exit /b 0
