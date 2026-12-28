; 两个版本的卸载器会递归清理安装目录，禁止共用或互相嵌套。
!include "FileFunc.nsh"

; 目录尚未创建时 NSIS 的 GetFullPathName 可能返回空串，先按 Win32 规则规范化。
!macro NormalizeInstallPath Source Target
    StrCpy $5 "${Source}"
    System::Call 'kernel32::GetFullPathNameW(w r5, i ${NSIS_MAX_STRLEN}, w .r6, p 0) i .r3'
    IntCmp $3 0 conflict conflict 0
    IntCmp $3 ${NSIS_MAX_STRLEN} conflict 0 conflict
    StrCpy $3 $6 1 -1
    StrCmp $3 "\" 0 +2
    StrCpy $6 $6 -1
    StrCpy ${Target} "$6\"
!macroend

!macro RejectInstallOverlap Other
    !insertmacro NormalizeInstallPath "${Other}" $1
    StrLen $2 $1
    StrCpy $3 $0 $2
    StrCmp $3 $1 conflict
    StrLen $2 $0
    StrCpy $3 $1 $2
    StrCmp $3 $0 conflict
!macroend

Function CheckInstallSeparation
    !insertmacro NormalizeInstallPath "$INSTDIR" $0
!ifdef BETA_DIR
    !insertmacro RejectInstallOverlap "C:\GILDATA\WarrenqF1"
    ReadRegStr $4 HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\GILDATAWarrenqF1" "InstallLocation"
!else
    !insertmacro RejectInstallOverlap "$LOCALAPPDATA\Programs\GILDATA\WarrenqF1Beta"
    ReadRegStr $4 HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\GILDATAWarrenqF1Beta" "InstallLocation"
    IfFileExists "$INSTDIR\.warrenq-f1-beta" conflict
!endif
    StrCmp $4 "" parents
    !insertmacro RejectInstallOverlap "$4"
    parents:
    StrCpy $1 $0 -1
    nextParent:
    ${GetParent} "$1" $2
    StrCmp $2 "" done
    StrCmp $2 $1 done
    IfFileExists "$2\WarrenqF1.Desktop.exe" conflict
    IfFileExists "$2\.warrenq-f1-beta" conflict
    StrCpy $1 $2
    Goto nextParent
    conflict:
    MessageBox MB_OK|MB_ICONSTOP "正式版和测试版不能共用或相互嵌套安装目录。请重新选择安装位置。" /SD IDOK
    Abort
    done:
FunctionEnd
