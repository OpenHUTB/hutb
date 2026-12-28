@echo off
setlocal enabledelayedexpansion
chcp 65001

:: Modified from Package.bat

rem don't remove next two empty lines after next
set LF=^


rem Bat script that compiles and exports the carla project (carla.org)
rem Run it through a cmd with the x64 Visual C++ Toolset enabled.
rem https://wiki.unrealengine.com/How_to_package_your_game_with_commands

rem 只表示将要“运行的”bat命令的folder，不包含bat名称自己。
rem 注意，不是“运行处”的folder （该功能用%cd%实现）
rem %0-%9代表的是batch文件的参数。%1-%9 是batch名称之后的命令行参数，%0代表batch文件自己。
rem d表示盘符，p表示不带盘符的路径，那么dp就表示带盘符的路径
set LOCAL_PATH=%~dp0
rem 当前运行脚本的文件名
rem -[Check]
set FILE_N=-[%~n0]:

rem 打印批处理脚本的参数（为了调试）
rem Print batch params (debug purpose)
:: -[Check]: [Batch params]:
echo %FILE_N% [Batch params]: %*

rem 衡量测试的总共时间
rem Measure overall execution time of testing
call :get_current_time_in_seconds T_START_OVERALL

:: 解析参数
rem ==============================================================================
rem -- Parse arguments -----------------------------------------------------------
rem ==============================================================================

set DOC_STRING="Run unit tests."
set USAGE_STRING="Usage: %FILE_N% [-h|--help] [--gdb] [--xml] [--gtest_args=ARGS] [--python-version=VERSION]"

set IS_DEBUG=false

set XML_OUTPUT=false
set LIBCARLA_RELEASE=false
set LIBCARLA_DEBUG=false
set SMOKE_TESTS=false
set VR_TESTS=false
set PYTHON_API=false
set RUN_BENCHMARK=false
set AIR_TESTS=false
set WATER_TESTS=false
set SENSOR_TESTS=false
set PYTHON_TESTS=false
set MEASURE_TIME=true
set UPLOAD_DOWNLOAD=false


rem set home_dir=%LOCAL_PATH%..\..\
rem 相对路径转换为完整的绝对路径
rem for %%i in ("%home_dir%") do set home_dir=%%~fi
set python_dir=%ROOT_PATH%Build\dependencies\prerequisites\miniconda3\envs\hutb_3.8\
set python_path=%python_dir%python.exe
set pip_path=%python_dir%Scripts\pip.exe
echo python_path: %python_path%


rem Get the directory where CarlaUE4 is located (refer to Package.bat).
for /f %%i in ('git rev-parse --short HEAD') do set CARLA_VERSION=%%i
if not defined CARLA_VERSION goto bad_exit

rem If the "dirty" suffix is ​​present, it indicates that the package was compiled after switching between multiple versions, and this package is also used during testing.
rem (Solve the problem of not being able to find the executable file in the dirty directory during testing)
if exist %INSTALLATION_DIR%UE4Carla/%CARLA_VERSION%-dirty/ (
    set CARLA_VERSION=%CARLA_VERSION%-dirty
)




:arg-parse
if not "%1"=="" (
    if "%1"=="--all" (
        set SMOKE_TESTS=true
        set LIBCARLA_RELEASE=true
        set LIBCARLA_DEBUG=true
        set PYTHON_API=true
        set UPLOAD_DOWNLOAD=true
    )

    if "%1"=="--debug" (
        set IS_DEBUG=true
    )

    if "%1"=="--upload" (
        set UPLOAD_DOWNLOAD=true
        shift
    )

    if "%1"=="--xml" (
        set XML_OUTPUT=true
        shift
    )

    if "%1"=="--smoke" (
        set SMOKE_TESTS=true
        shift
    )

    if "%1"=="--air" (
        set AIR_TESTS=true
        shift
    )

    if "%1"=="--water" (
        set WATER_TESTS=true
        shift
    )

    if "%1"=="--sensorfusion" (
        set SENSOR_TESTS=true
        shift
    )

    if "%1"=="--vr" (
        set VR_TESTS=true
        shift
    )

    if "%1"=="--python" (
        set PYTHON_TESTS=true
        shift
    )

    if "%1"=="--python-api" (
        set PYTHON_API=true
        shift
    )

    if "%1"=="-h" (
        echo %DOC_STRING%
        echo %USAGE_STRING%
        GOTO :eof
    )

    if "%1"=="--help" (
        echo %DOC_STRING%
        echo %USAGE_STRING%
        GOTO :eof
    )

    shift
    goto :arg-parse
)

rem The directory of CarlaUE4.exe
set BUILD_FOLDER=%INSTALLATION_DIR%UE4Carla/%CARLA_VERSION%/
rem debug only with rename (CARLA_VERSION to debug)
if %IS_DEBUG%==true (
    set BUILD_FOLDER=%INSTALLATION_DIR%UE4Carla\debug\
)

set exe_dir=%BUILD_FOLDER:\=/%WindowsNoEditor/%
set exe_path=%BUILD_FOLDER:/=\%WindowsNoEditor\CarlaUE4.exe

if %WATER_TESTS%==true (
    echo switch to WATER configuration by replacing the settings.json file
    if exist "%BUILD_FOLDER:/=\%WindowsNoEditor\settings_rov.json" (
        copy /Y "%BUILD_FOLDER:/=\%WindowsNoEditor\settings_rov.json" "%BUILD_FOLDER:/=\%WindowsNoEditor\settings.json"
    )
)

if %SENSOR_TESTS%==true (
    echo switch to SENSOR FUSION configuration by replacing the settings.json file
    if exist "%BUILD_FOLDER:/=\%WindowsNoEditor\settings_sensorfusion.json" (
        copy /Y "%BUILD_FOLDER:/=\%WindowsNoEditor\settings_sensorfusion.json" "%BUILD_FOLDER:/=\%WindowsNoEditor\settings.json"
    ) else (
        echo [sensorfusion] settings_sensorfusion.json not found in package, use repo copy instead
        copy /Y "%ROOT_PATH:/=\%Unreal\CarlaUE4\settings_sensorfusion.json" "%BUILD_FOLDER:/=\%WindowsNoEditor\settings.json"
    )
    if errorlevel 1 (
        echo [sensorfusion] ERROR: failed to copy settings_sensorfusion.json to settings.json
        goto bad_exit
    )
    findstr /C:"SensorFusion" "%BUILD_FOLDER:/=\%WindowsNoEditor\settings.json" >nul
    if errorlevel 1 (
        echo [sensorfusion] ERROR: settings.json has no SensorFusion block - SensorFusion.Enabled is not true
        goto bad_exit
    )
)


rem ============================================================================
rem -- Launch Serve for test ---------------------------------------------------
rem ============================================================================


if %UPLOAD_DOWNLOAD%==true (
    cd /d %ROOT_PATH%Util
    rem  --distpath %INSTALLATION_DIR%UE4Carla
    rem %pip_path% install Pyinstaller
    %python_dir%Scripts\pyinstaller.exe hutb_downloader.spec

    rem %pip_path% install gitpython
    rem Upload the compiled package to the remote server and download the compiled package.
    rem python %ROOT_PATH%Util\download_from_git.py -u release
    cd %ROOT_PATH%Util\dist\
    hutb_downloader.exe  -u release
    rem Test download distribution package
    hutb_downloader.exe
    cd /d %ROOT_PATH%
) else (
    echo Skipping upload and download of package for version %CARLA_VERSION%.
)


rem If exist CarlaUE4.exe process, kill it
call :stop_test_service
:: use command "start" to launch a new service process. Otherwise stuck
if exist %exe_path% (
    :: prevent to Choose Vehicle when launching the service, which will cause the service to be stuck and fail to run smoke tests.
    cd /d %exe_dir%
    if %IS_DEBUG%==false (
        echo Unreal service is launching with command: start %exe_path% -RenderOffscreen --carla-rpc-port=3654 --carla-streaming-port=0 -nosound
        start %exe_path% -RenderOffscreen --carla-rpc-port=3654 --carla-streaming-port=0 -nosound
    ) else (
        echo Unreal service is launching with command: start %exe_path% --carla-rpc-port=3654 --carla-streaming-port=0 -nosound
        start %exe_path% --carla-rpc-port=3654 --carla-streaming-port=0 -nosound
    )
    
) else (
    echo Error: %exe_path% not exitst.
    goto bad_exit
)


rem ============================================================================
rem -- Install Python packages -------------------------------------------------
rem ============================================================================
if %IS_DEBUG%==false (
    for /l %%i in (14,-1,7) do (
        call conda activate hutb_3.%%i
        pip install -r %ROOT_PATH:/=\%PythonAPI\test\requirements.txt -i http://mirrors.aliyun.com/pypi/simple --trusted-host mirrors.aliyun.com
        if %%i==7 (
            rem Python 3.7 whl file has "cp37m" in its name, while Python 3.8-3.11 whl files have "cp3%%i" in their names.
            echo pip install --force-reinstall  %BUILD_FOLDER:\=/%WindowsNoEditor/PythonAPI/carla/dist/hutb-%API_VERSION%-cp3%%i-cp3%%im-win_amd64.whl
            pip uninstall --yes hutb
            pip install  %BUILD_FOLDER:\=/%WindowsNoEditor/PythonAPI/carla/dist/hutb-%API_VERSION%-cp3%%i-cp3%%im-win_amd64.whl
        ) else (
            echo pip install --force-reinstall  %BUILD_FOLDER:\=/%WindowsNoEditor/PythonAPI/carla/dist/hutb-%API_VERSION%-cp3%%i-cp3%%i-win_amd64.whl
            pip uninstall --yes hutb
            pip install  %BUILD_FOLDER:\=/%WindowsNoEditor/PythonAPI/carla/dist/hutb-%API_VERSION%-cp3%%i-cp3%%i-win_amd64.whl
        )
    )
)


:: goto success



rem ============================================================================
rem -- Run Carla-Air example tests ---------------------------------------------
rem ============================================================================

:: AIR_TESTS
if %AIR_TESTS%==true (
    echo Running Carla-Air example tests...
    for /l %%i in (14,-1,7) do (
        echo Running Carla-Air Python API for Python %%i example tests.
        call conda activate hutb_3.%%i
        cd %ROOT_PATH:/=\%PythonAPI\examples\air\
        rem AirSim: python 3.7 - 3.11 is normal, but 3.12, 3.13, 3.14 is abnormal: No module named 'backports'
        rem requirements: backports.weakref, backports.ssl_match_hostname
        rem 判定必须用 !errorlevel!：块内的 %errorlevel% 会在解析期就被
        rem 替换成进入本段之前的旧值，判定恒为真，脚本失败永远不会被发现。
        timeout /t 7 /nobreak >nul
        for %%s in (01_hello_world.py 02_weather_control.py 03_spawn_traffic.py 04_sensor_capture.py) do (
            echo python %%s --port 3654
            python %%s --port 3654
            if !errorlevel! neq 0 (
                echo AIR test failed: %%s for Python 3.%%i.
                goto bad_exit
            )
        )
        echo Finished Carla-Air Python API for Python %%i example tests.
    )
)


rem ============================================================================
rem -- Run Python API unit tests -----------------------------------------------
rem ============================================================================


if %XML_OUTPUT%==true (
    set EXTRA_ARGS="-X"
) else (
    set EXTRA_ARGS=""
)

if %PYTHON_API%==true (
    echo Current directory: %cd%
    for /l %%i in (14,-1,7) do (
        echo Running Python API for Python 3.%%i unit tests.
        where conda
        :: call D:\software\anaconda3\Scripts\activate.bat hutb_3.%%i && python --version
        call conda activate hutb_3.%%i
        echo Current Python path: 
        where python
        echo Current Pip path:
        where pip
        cd %ROOT_PATH:/=\%PythonAPI\test\unit\
        for %%t in (test_transform test_vehicle) do (
            python -m nose2 %%t
            if !errorlevel! neq 0 (
                echo Python API unit test failed: %%t for Python 3.%%i.
                goto bad_exit
            )
        )
    )

    if %XML_OUTPUT%==true (
        move test-results.xml %CARLA_TEST_RESULTS_FOLDER%\python-api-3.xml
    )
)


cd %ROOT_PATH:/=\%PythonAPI\test\



rem ============================================================================
rem -- Run smoke tests ---------------------------------------------------------
rem ============================================================================

call :get_current_time_in_seconds T_START_DO_TEST


if %SMOKE_TESTS%==true (
    echo Current directory: %cd%
    for /f "delims=*" %%a in (smoke_test_list.txt) do (
        set smoke_list=%%a
        goto :read_done
    )
    :read_done
    echo Smoke list: %smoke_list%
    for /l %%i in (14,-1,7) do (
        echo Running smoke tests for Python 3.%%i
        call conda activate hutb_3.%%i
        echo Current Python path: 
        where python
        echo python -m nose2 -v %smoke_list%
        python -m nose2 -v %smoke_list%
        if !errorlevel! neq 0 (
            echo Smoke tests failed for Python 3.%%i.
            goto bad_exit
        )
    )
)



call :get_current_time_in_seconds T_END_DO_TEST
set /A ELAPSED_TIME=!T_END_DO_TEST! - !T_START_DO_TEST!
if %MEASURE_TIME%==true if %SMOKE_TESTS%==true echo %FILE_N% [TIME]: Running smoke test took !ELAPSED_TIME! seconds.


rem ============================================================================
rem -- Run VR tests ---------------------------------------------------------
rem ============================================================================

call :get_current_time_in_seconds T_START_DO_TEST


if %VR_TESTS%==true (
    echo Testing VR... 
    echo Current directory: %cd%
    for /l %%i in (14,-1,7) do (
        echo Running VR tests for Python 3.%%i
        call conda activate hutb_3.%%i
        echo Current Python path: 
        where python
        timeout /t 10 /nobreak > NUL
        echo Switch to VR mode...
        python ../util/config.py -p 3654 --map Town10HD?GAME=VR
        if !errorlevel! neq 0 (
            echo Switching to VR mode failed with errorlevel !errorlevel! for Python 3.%%i.
            goto bad_exit
        )
        python ./function/test_VR_diagram_mode.py
        rem 判断是否正常退出（块内必须用 !errorlevel!，原因见 Carla-Air 测试段）
        if !errorlevel! equ 0 (
            echo VR test passed.
        ) else (
            echo VR test failed with errorlevel !errorlevel! for Python 3.%%i.
            goto bad_exit
        )
    )

    echo Checking packaged DReyeVR launcher and HandPose files...
    for %%f in (
        "StartPimaxVR.ps1"
        "StartDrivingStudy.ps1"
        "StartDrivingStudy.cmd"
        "Util\HandPose\README.md"
        "Util\HandPose\record_hands.py"
        "Util\HandPose\replay_arms.py"
    ) do (
        if not exist "%exe_dir:/=\%%%~f" (
            echo Error: Missing packaged VR/HandPose file: %exe_dir:/=\%%%~f
            goto bad_exit
        )
    )
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%ROOT_PATH:/=\%Util\Tests\TestPimaxLauncher.ps1"
    if !errorlevel! neq 0 goto bad_exit
    powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%ROOT_PATH:/=\%StartDrivingStudy.ps1" -ValidateOnly
    if !errorlevel! neq 0 goto bad_exit
    powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%exe_dir:/=\%StartDrivingStudy.ps1" -ValidateOnly
    if !errorlevel! neq 0 goto bad_exit
    python -m py_compile "%ROOT_PATH:/=\%Util\HandPose\record_hands.py" "%ROOT_PATH:/=\%Util\HandPose\replay_arms.py"
    if !errorlevel! neq 0 goto bad_exit
)

rem if %VR_TESTS%==true if exist "%ROOT_PATH:/=\%Unreal\CarlaUE4\Binaries\Win64\UE4Editor-CarlaUE4.dll" (
rem     echo Running Unreal C++ automation tests ^(HUTB.*^)...
rem     if exist "%ROOT_PATH:/=\%Build\engine\Engine\Binaries\Win64\UE4Editor-Cmd.exe" (
rem         powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%ROOT_PATH:/=\%Util\Tests\RunPimaxTests.ps1" -UE4Root "%ROOT_PATH:/=\%Build\engine"
rem     ) else (
rem         powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%ROOT_PATH:/=\%Util\Tests\RunPimaxTests.ps1"
rem     )
rem     if !errorlevel! neq 0 goto bad_exit
rem )


rem ============================================================================
rem -- Run sensor-fusion tests -------------------------------------------------
rem ============================================================================

call :get_current_time_in_seconds T_START_DO_TEST


if %SENSOR_TESTS%==true (
    echo Testing sensor fusion - unified outlet on ZMQ 5560...
    echo Current directory: %cd%
    for /l %%i in (14,-1,7) do (
        echo Running sensor-fusion tests for Python 3.%%i
        call conda activate hutb_3.%%i
        echo Current Python path: 
        where python
        python ./sensorfusion/test_sensor_fusion.py --carla-port 3654
        if !errorlevel! neq 0 (
            echo Sensor-fusion test failed with errorlevel !errorlevel! for Python 3.%%i.
            goto bad_exit
        )
    )
)


rem ============================================================================
rem -- Run water tests ---------------------------------------------------------
rem ============================================================================

call :get_current_time_in_seconds T_START_DO_TEST


if %WATER_TESTS%==true (
    echo Testing water... 
    echo Current directory: %cd%
    for /l %%i in (14,-1,7) do (
        echo Running water tests for Python 3.%%i
        call conda activate hutb_3.%%i
        echo Current Python path: 
        where python
        timeout /t 10 /nobreak > NUL
        echo Switch to water mode...
        python ./holoocean/airsim_rov.py --port 3654
        rem check test exit status
        if %errorlevel% equ 0 (
            echo Water ROV test passed.
        ) else (
            echo Water ROV test failed with errorlevel %errorlevel%.
            goto bad_exit
        )
    )
)


rem ============================================================================
rem -- Run Python packaging tests ----------------------------------------------
rem ============================================================================
if %PYTHON_TESTS%==true (
    echo Testing Python packaging... 
    echo Current directory: %cd%

    rem 块内 set 的变量和 errorlevel 都必须用 !...! 读取：%...% 在解析期就已被替换，
    rem 读到的是进入本段之前的旧值（PYTHON_PATH 为空，errorlevel 恒为 0）。
    set PYTHON_PATH=%BUILD_FOLDER:/=\%WindowsNoEditor\Python\python.exe
    echo %FILE_N% Checking if Python is packaged: !PYTHON_PATH!
    "!PYTHON_PATH!" --version
    if !errorlevel! neq 0 (
        echo Python packaging test failed: packaged Python could not be run, errorlevel !errorlevel!.
        goto bad_exit
    )
    "!PYTHON_PATH!" -m pip list
    if !errorlevel! equ 0 (
        echo Python packaging test passed.
    ) else (
        echo Python packaging test failed with level !errorlevel!.
        goto bad_exit
    )
)


call :get_current_time_in_seconds T_END_DO_TEST
set /A ELAPSED_TIME=!T_END_DO_TEST! - !T_START_DO_TEST!
if %MEASURE_TIME%==true if %VR_TESTS%==true echo %FILE_N% [TIME]: Running VR test took !ELAPSED_TIME! seconds.


rem ============================================================================
rem -- kill service process after test -----------------------------------------
rem ============================================================================
:: pause 5 seconds to wait for the service to be ready, otherwise the service process will be not killed with no test task.
timeout /t 10 /nobreak > NUL
echo Killing Unreal service process after test...
call :stop_test_service


call :get_current_time_in_seconds T_END_OVERALL
set /A ELAPSED_TIME=!T_END_OVERALL! - !T_START_OVERALL!
if %MEASURE_TIME%==true echo %FILE_N% [TIME]: Overall testing took !ELAPSED_TIME! seconds.


goto success




rem ============================================================================
rem -- Helper functions --------------------------------------------------------
rem ============================================================================

:get_current_time_in_seconds
    for /f %%a in ('powershell -command "[int]((Get-Date -UFormat '%%s') -split ',.')[0]"') do set %1=%%a
    goto :eof

rem Kill the Unreal service listening on the test port (3654).
:stop_test_service
    for /f "tokens=5" %%a in ('netstat -ano ^| findstr :3654') do taskkill /F /PID %%a
    goto :eof


rem ============================================================================
rem -- Messages and Errors -----------------------------------------------------
rem ============================================================================

:success
    echo.
    goto good_exit

:good_exit
    endlocal
    exit /b 0

:bad_exit
    rem 测试失败时也要结束服务进程，否则模拟器会一直留在自托管的 runner 上，
    rem 占用 3654 端口并锁住工作区中的发行包文件。
    echo Killing Unreal service process after failed test...
    call :stop_test_service
    endlocal
    exit /b 1
