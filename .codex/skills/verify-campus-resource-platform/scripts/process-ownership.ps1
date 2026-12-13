$ErrorActionPreference = "Stop"

if (-not ("CampusProcessOwnership" -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public sealed class CampusProcessLaunch
{
    public int Pid;
    public IntPtr JobHandle;
    public IntPtr ProcessHandle;
    public IntPtr ThreadHandle;
    public IntPtr OwnershipHandle;
    public string OwnershipMarker;
}

public sealed class CampusProcessEntry
{
    public int Pid;
    public int ParentPid;
    public string StartTimeUtc;
    public string ExecutablePath;
    public string ProcessName;
}

public static class CampusProcessOwnership
{
    private const uint CREATE_SUSPENDED = 0x00000004;
    private const uint CREATE_NEW_PROCESS_GROUP = 0x00000200;
    private const uint EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
    private const uint CREATE_NO_WINDOW = 0x08000000;
    private const uint FILE_SHARE_READ = 0x00000001;
    private const uint CREATE_ALWAYS = 2;
    private const uint FILE_ATTRIBUTE_NORMAL = 0x00000080;
    private const uint GENERIC_WRITE = 0x40000000;
    private const uint STARTF_USESTDHANDLES = 0x00000100;
    private const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000;
    private const int JobObjectExtendedLimitInformation = 9;
    private static readonly IntPtr PROC_THREAD_ATTRIBUTE_JOB_LIST =
        new IntPtr(0x0002000D);
    private const uint TH32CS_SNAPPROCESS = 0x00000002;
    private const uint PROCESS_QUERY_INFORMATION = 0x0400;
    private const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
    private const uint PROCESS_DUP_HANDLE = 0x0040;
    private const uint SYNCHRONIZE = 0x00100000;
    private const uint WAIT_TIMEOUT = 0x00000102;
    private const int ProcessHandleInformation = 51;
    private const uint STATUS_INFO_LENGTH_MISMATCH = 0xC0000004;
    private const int ERROR_BROKEN_PIPE = 109;
    private const int ERROR_ALREADY_EXISTS = 183;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFO
    {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public int dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION
    {
        public IntPtr hProcess;
        public IntPtr hThread;
        public int dwProcessId;
        public int dwThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct STARTUPINFOEX
    {
        public STARTUPINFO StartupInfo;
        public IntPtr lpAttributeList;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SECURITY_ATTRIBUTES
    {
        public int nLength;
        public IntPtr lpSecurityDescriptor;
        public int bInheritHandle;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IO_COUNTERS
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PROCESSENTRY32W
    {
        public uint dwSize;
        public uint cntUsage;
        public int th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public int th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FILETIME
    {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_HANDLE_TABLE_ENTRY_INFO
    {
        public IntPtr HandleValue;
        public UIntPtr HandleCount;
        public UIntPtr PointerCount;
        public uint GrantedAccess;
        public uint ObjectTypeIndex;
        public uint HandleAttributes;
        public uint Reserved;
    }

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateJobObject(IntPtr securityAttributes, string name);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateEvent(
        ref SECURITY_ATTRIBUTES securityAttributes,
        bool manualReset,
        bool initialState,
        string name);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr OpenEvent(uint desiredAccess, bool inheritHandle, string name);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(
        IntPtr job,
        int informationClass,
        IntPtr information,
        uint informationLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(
        IntPtr attributeList,
        int attributeCount,
        int flags,
        ref IntPtr size);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(
        IntPtr attributeList,
        uint flags,
        IntPtr attribute,
        IntPtr value,
        IntPtr size,
        IntPtr previousValue,
        IntPtr returnSize);

    [DllImport("kernel32.dll")]
    private static extern void DeleteProcThreadAttributeList(IntPtr attributeList);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateJobObject(IntPtr job, uint exitCode);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CreateProcess(
        string applicationName,
        StringBuilder commandLine,
        IntPtr processAttributes,
        IntPtr threadAttributes,
        bool inheritHandles,
        uint creationFlags,
        IntPtr environment,
        string currentDirectory,
        IntPtr startupInfo,
        out PROCESS_INFORMATION processInformation);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateFile(
        string fileName,
        uint desiredAccess,
        uint shareMode,
        ref SECURITY_ATTRIBUTES securityAttributes,
        uint creationDisposition,
        uint flagsAndAttributes,
        IntPtr templateFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint ResumeThread(IntPtr thread);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateProcess(IntPtr process, uint exitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint processId);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool Process32FirstW(IntPtr snapshot, ref PROCESSENTRY32W entry);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool Process32NextW(IntPtr snapshot, ref PROCESSENTRY32W entry);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint desiredAccess, bool inheritHandle, int processId);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetProcessTimes(
        IntPtr process,
        out FILETIME creation,
        out FILETIME exit,
        out FILETIME kernel,
        out FILETIME user);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool QueryFullProcessImageName(
        IntPtr process,
        uint flags,
        StringBuilder executableName,
        ref uint size);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentProcessId();

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint GetProcessId(IntPtr process);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool DuplicateHandle(
        IntPtr sourceProcessHandle,
        IntPtr sourceHandle,
        IntPtr targetProcessHandle,
        out IntPtr targetHandle,
        uint desiredAccess,
        bool inheritHandle,
        uint options);

    [DllImport("kernelbase.dll", SetLastError = true)]
    private static extern bool CompareObjectHandles(
        IntPtr firstObjectHandle,
        IntPtr secondObjectHandle);

    [DllImport("ntdll.dll")]
    private static extern uint NtQueryInformationProcess(
        IntPtr processHandle,
        int processInformationClass,
        IntPtr processInformation,
        uint processInformationLength,
        out uint returnLength);

    private static void ThrowWin32(string operation)
    {
        int code = Marshal.GetLastWin32Error();
        throw new Win32Exception(code, operation + " failed.");
    }

    private static void SetKillOnClose(IntPtr job, bool enabled)
    {
        var information = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
        information.BasicLimitInformation.LimitFlags =
            enabled ? JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE : 0;
        int length = Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
        IntPtr buffer = Marshal.AllocHGlobal(length);
        try
        {
            Marshal.StructureToPtr(information, buffer, false);
            if (!SetInformationJobObject(
                job,
                JobObjectExtendedLimitInformation,
                buffer,
                (uint)length))
            {
                ThrowWin32("SetInformationJobObject");
            }
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    private static IntPtr OpenLogFile(string path)
    {
        var security = new SECURITY_ATTRIBUTES();
        security.nLength = Marshal.SizeOf(typeof(SECURITY_ATTRIBUTES));
        security.bInheritHandle = 1;
        IntPtr handle = CreateFile(
            path,
            GENERIC_WRITE,
            FILE_SHARE_READ,
            ref security,
            CREATE_ALWAYS,
            FILE_ATTRIBUTE_NORMAL,
            IntPtr.Zero);
        if (handle == new IntPtr(-1))
        {
            ThrowWin32("CreateFile");
        }
        return handle;
    }

    private static bool IsValidHex32(string value)
    {
        if (String.IsNullOrEmpty(value) || value.Length != 32)
        {
            return false;
        }
        for (int i = 0; i < value.Length; i++)
        {
            char c = value[i];
            bool isHex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
            if (!isHex)
            {
                return false;
            }
        }
        return true;
    }

    private static bool TryExtractOwnershipEventName(string marker, out string eventName)
    {
        eventName = null;
        const string prefix = "event:Local\\CampusVerifyOwned_";
        if (String.IsNullOrEmpty(marker) ||
            !marker.StartsWith(prefix, StringComparison.Ordinal))
        {
            return false;
        }
        string suffix = marker.Substring(prefix.Length);
        if (suffix.Length == 32)
        {
            if (!IsValidHex32(suffix))
            {
                return false;
            }
        }
        else if (suffix.Length == 65 && suffix[32] == '_')
        {
            if (!IsValidHex32(suffix.Substring(0, 32)) || !IsValidHex32(suffix.Substring(33, 32)))
            {
                return false;
            }
        }
        else
        {
            return false;
        }
        eventName = marker.Substring("event:".Length);
        return true;
    }

    private static bool TryGetProcessHandles(
        IntPtr processHandle,
        out PROCESS_HANDLE_TABLE_ENTRY_INFO[] handles)
    {
        handles = null;
        uint bufferSize = 65536;
        for (int attempt = 0; attempt < 8; attempt++)
        {
            IntPtr buffer = Marshal.AllocHGlobal((int)bufferSize);
            try
            {
                uint returnLength;
                uint status = NtQueryInformationProcess(
                    processHandle,
                    ProcessHandleInformation,
                    buffer,
                    bufferSize,
                    out returnLength);
                if (status == STATUS_INFO_LENGTH_MISMATCH)
                {
                    bufferSize = Math.Max(bufferSize * 2, returnLength + 4096);
                    if (bufferSize > 16 * 1024 * 1024)
                    {
                        return false;
                    }
                    continue;
                }
                if (status != 0)
                {
                    return false;
                }
                ulong count = (ulong)Marshal.ReadIntPtr(buffer).ToInt64();
                int headerSize = IntPtr.Size * 2;
                int entrySize = Marshal.SizeOf(typeof(PROCESS_HANDLE_TABLE_ENTRY_INFO));
                if (count > 262144 ||
                    (ulong)headerSize + (count * (ulong)entrySize) > (ulong)bufferSize)
                {
                    return false;
                }
                handles = new PROCESS_HANDLE_TABLE_ENTRY_INFO[count];
                for (ulong index = 0; index < count; index++)
                {
                    IntPtr entryPtr = new IntPtr(
                        buffer.ToInt64() + headerSize + (long)(index * (ulong)entrySize));
                    handles[index] = (PROCESS_HANDLE_TABLE_ENTRY_INFO)Marshal.PtrToStructure(
                        entryPtr,
                        typeof(PROCESS_HANDLE_TABLE_ENTRY_INFO));
                }
                return true;
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
        }
        return false;
    }

    public static CampusProcessLaunch StartSuspended(
        string executablePath,
        string arguments,
        string workingDirectory,
        string outputPath,
        string errorPath)
    {
        return StartSuspended(
            executablePath,
            arguments,
            workingDirectory,
            outputPath,
            errorPath,
            null);
    }

    public static CampusProcessLaunch StartSuspended(
        string executablePath,
        string arguments,
        string workingDirectory,
        string outputPath,
        string errorPath,
        string runId)
    {
        if (!String.IsNullOrEmpty(runId) && !IsValidHex32(runId))
        {
            throw new ArgumentException("Invalid verification run identifier.", "runId");
        }
        IntPtr job = CreateJobObject(IntPtr.Zero, null);
        if (job == IntPtr.Zero)
        {
            ThrowWin32("CreateJobObject");
        }

        IntPtr outputHandle = IntPtr.Zero;
        IntPtr errorHandle = IntPtr.Zero;
        IntPtr ownershipHandle = IntPtr.Zero;
        IntPtr attributeList = IntPtr.Zero;
        bool attributeListInitialized = false;
        IntPtr startupInfoBuffer = IntPtr.Zero;
        IntPtr jobHandleBuffer = IntPtr.Zero;
        string ownershipMarker = String.IsNullOrEmpty(runId)
            ? ("event:Local\\CampusVerifyOwned_" + Guid.NewGuid().ToString("N"))
            : ("event:Local\\CampusVerifyOwned_" + runId + "_" + Guid.NewGuid().ToString("N"));
        PROCESS_INFORMATION process = new PROCESS_INFORMATION();
        try
        {
            SetKillOnClose(job, true);
            var ownershipSecurity = new SECURITY_ATTRIBUTES();
            ownershipSecurity.nLength = Marshal.SizeOf(typeof(SECURITY_ATTRIBUTES));
            ownershipSecurity.bInheritHandle = 1;
            ownershipHandle = CreateEvent(
                ref ownershipSecurity,
                false,
                false,
                ownershipMarker.Substring("event:".Length));
            if (ownershipHandle == IntPtr.Zero)
            {
                ThrowWin32("CreateEvent");
            }
            if (Marshal.GetLastWin32Error() == ERROR_ALREADY_EXISTS)
            {
                throw new InvalidOperationException("Ownership event already existed before process launch.");
            }
            IntPtr attributeListSize = IntPtr.Zero;
            InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attributeListSize);
            attributeList = Marshal.AllocHGlobal(attributeListSize);
            if (!InitializeProcThreadAttributeList(
                attributeList,
                1,
                0,
                ref attributeListSize))
            {
                ThrowWin32("InitializeProcThreadAttributeList");
            }
            attributeListInitialized = true;
            jobHandleBuffer = Marshal.AllocHGlobal(IntPtr.Size);
            Marshal.WriteIntPtr(jobHandleBuffer, job);
            if (!UpdateProcThreadAttribute(
                attributeList,
                0,
                PROC_THREAD_ATTRIBUTE_JOB_LIST,
                jobHandleBuffer,
                new IntPtr(IntPtr.Size),
                IntPtr.Zero,
                IntPtr.Zero))
            {
                ThrowWin32("UpdateProcThreadAttribute");
            }

            outputHandle = OpenLogFile(outputPath);
            errorHandle = OpenLogFile(errorPath);

            var startup = new STARTUPINFOEX();
            startup.StartupInfo.cb = Marshal.SizeOf(typeof(STARTUPINFOEX));
            startup.StartupInfo.dwFlags = (int)STARTF_USESTDHANDLES;
            startup.StartupInfo.hStdInput = IntPtr.Zero;
            startup.StartupInfo.hStdOutput = outputHandle;
            startup.StartupInfo.hStdError = errorHandle;
            startup.lpAttributeList = attributeList;
            startupInfoBuffer = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(STARTUPINFOEX)));
            Marshal.StructureToPtr(startup, startupInfoBuffer, false);

            string commandLineText = "\"" + executablePath + "\"";
            if (!String.IsNullOrEmpty(arguments))
            {
                commandLineText += " " + arguments;
            }
            var commandLine = new StringBuilder(commandLineText, 32768);
            uint flags = CREATE_SUSPENDED | CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW |
                EXTENDED_STARTUPINFO_PRESENT;
            if (!CreateProcess(
                executablePath,
                commandLine,
                IntPtr.Zero,
                IntPtr.Zero,
                true,
                flags,
                IntPtr.Zero,
                workingDirectory,
                startupInfoBuffer,
                out process))
            {
                ThrowWin32("CreateProcess");
            }

            return new CampusProcessLaunch
            {
                Pid = process.dwProcessId,
                JobHandle = job,
                ProcessHandle = process.hProcess,
                ThreadHandle = process.hThread,
                OwnershipHandle = ownershipHandle,
                OwnershipMarker = ownershipMarker
            };
        }
        catch
        {
            if (process.hProcess != IntPtr.Zero)
            {
                TerminateProcess(process.hProcess, 1);
                CloseHandle(process.hProcess);
            }
            if (process.hThread != IntPtr.Zero)
            {
                CloseHandle(process.hThread);
            }
            if (job != IntPtr.Zero)
            {
                TerminateJobObject(job, 1);
                CloseHandle(job);
            }
            if (ownershipHandle != IntPtr.Zero)
            {
                CloseHandle(ownershipHandle);
            }
            throw;
        }
        finally
        {
            if (attributeList != IntPtr.Zero)
            {
                if (attributeListInitialized)
                {
                    DeleteProcThreadAttributeList(attributeList);
                }
                Marshal.FreeHGlobal(attributeList);
            }
            if (startupInfoBuffer != IntPtr.Zero)
            {
                Marshal.FreeHGlobal(startupInfoBuffer);
            }
            if (jobHandleBuffer != IntPtr.Zero)
            {
                Marshal.FreeHGlobal(jobHandleBuffer);
            }
            if (outputHandle != IntPtr.Zero)
            {
                CloseHandle(outputHandle);
            }
            if (errorHandle != IntPtr.Zero)
            {
                CloseHandle(errorHandle);
            }
        }
    }

    public static void Resume(CampusProcessLaunch launch)
    {
        if (launch == null || launch.ThreadHandle == IntPtr.Zero)
        {
            throw new InvalidOperationException("Invalid suspended process handle.");
        }
        if (ResumeThread(launch.ThreadHandle) == UInt32.MaxValue)
        {
            ThrowWin32("ResumeThread");
        }
        CloseHandle(launch.ThreadHandle);
        launch.ThreadHandle = IntPtr.Zero;
    }

    public static void CloseProcessHandle(CampusProcessLaunch launch)
    {
        if (launch != null && launch.ProcessHandle != IntPtr.Zero)
        {
            CloseHandle(launch.ProcessHandle);
            launch.ProcessHandle = IntPtr.Zero;
        }
    }

    public static void CloseOwnershipHandle(CampusProcessLaunch launch)
    {
        if (launch != null && launch.OwnershipHandle != IntPtr.Zero)
        {
            if (!CloseHandle(launch.OwnershipHandle))
            {
                ThrowWin32("CloseHandle");
            }
            launch.OwnershipHandle = IntPtr.Zero;
        }
    }

    public static void ReleaseAndCloseJob(CampusProcessLaunch launch)
    {
        if (launch == null || launch.JobHandle == IntPtr.Zero)
        {
            throw new InvalidOperationException("Invalid job handle.");
        }
        SetKillOnClose(launch.JobHandle, false);
        if (!CloseHandle(launch.JobHandle))
        {
            ThrowWin32("CloseHandle");
        }
        launch.JobHandle = IntPtr.Zero;
    }

    public static void Abort(CampusProcessLaunch launch)
    {
        if (launch == null)
        {
            return;
        }
        if (launch.JobHandle != IntPtr.Zero)
        {
            TerminateJobObject(launch.JobHandle, 1);
            CloseHandle(launch.JobHandle);
            launch.JobHandle = IntPtr.Zero;
        }
        else if (launch.ProcessHandle != IntPtr.Zero)
        {
            TerminateProcess(launch.ProcessHandle, 1);
        }
        CloseProcessHandle(launch);
        if (launch.ThreadHandle != IntPtr.Zero)
        {
            CloseHandle(launch.ThreadHandle);
            launch.ThreadHandle = IntPtr.Zero;
        }
        if (launch.OwnershipHandle != IntPtr.Zero)
        {
            CloseHandle(launch.OwnershipHandle);
            launch.OwnershipHandle = IntPtr.Zero;
        }
    }

    public static string GetProcessImagePath(IntPtr processHandle)
    {
        if (processHandle == IntPtr.Zero)
        {
            throw new InvalidOperationException("Invalid process handle.");
        }
        var executableName = new StringBuilder(32768);
        uint executableLength = (uint)executableName.Capacity;
        if (!QueryFullProcessImageName(processHandle, 0, executableName, ref executableLength))
        {
            ThrowWin32("QueryFullProcessImageName");
        }
        return Path.GetFullPath(executableName.ToString());
    }

    public static CampusProcessEntry GetLaunchIdentity(CampusProcessLaunch launch)
    {
        if (launch == null || launch.ProcessHandle == IntPtr.Zero || launch.Pid <= 0)
        {
            throw new InvalidOperationException("Invalid process launch handle.");
        }
        if (WaitForSingleObject(launch.ProcessHandle, 0) != WAIT_TIMEOUT)
        {
            throw new InvalidOperationException("Isolated child exited before identity verification.");
        }
        FILETIME creation;
        FILETIME exit;
        FILETIME kernel;
        FILETIME user;
        if (!GetProcessTimes(launch.ProcessHandle, out creation, out exit, out kernel, out user))
        {
            ThrowWin32("GetProcessTimes");
        }
        var executableName = new StringBuilder(32768);
        uint executableLength = (uint)executableName.Capacity;
        if (!QueryFullProcessImageName(launch.ProcessHandle, 0, executableName, ref executableLength))
        {
            ThrowWin32("QueryFullProcessImageName");
        }
        if (WaitForSingleObject(launch.ProcessHandle, 0) != WAIT_TIMEOUT)
        {
            throw new InvalidOperationException("Isolated child exited before identity verification.");
        }
        long creationValue = ((long)creation.dwHighDateTime << 32) | creation.dwLowDateTime;
        string fullPath = Path.GetFullPath(executableName.ToString());
        return new CampusProcessEntry
        {
            Pid = launch.Pid,
            ParentPid = 0,
            StartTimeUtc = DateTime.FromFileTimeUtc(creationValue).ToString("o"),
            ExecutablePath = fullPath,
            ProcessName = Path.GetFileNameWithoutExtension(fullPath)
        };
    }

    public static bool OwnershipMarkerExists(string marker)
    {
        string name;
        if (!TryExtractOwnershipEventName(marker, out name))
        {
            return false;
        }
        IntPtr handle = OpenEvent(SYNCHRONIZE, false, name);
        if (handle == IntPtr.Zero)
        {
            return false;
        }
        CloseHandle(handle);
        return true;
    }

    public static bool ProcessHoldsOwnershipMarker(IntPtr processHandle, string marker)
    {
        if (processHandle == IntPtr.Zero)
        {
            return false;
        }
        uint targetPid = GetProcessId(processHandle);
        if (targetPid == 0 || targetPid == GetCurrentProcessId())
        {
            return false;
        }
        string name;
        if (!TryExtractOwnershipEventName(marker, out name))
        {
            return false;
        }
        IntPtr expectedEvent = OpenEvent(SYNCHRONIZE, false, name);
        if (expectedEvent == IntPtr.Zero)
        {
            return false;
        }
        try
        {
            IntPtr currentProcess = GetCurrentProcess();
            uint eventTypeIndex = UInt32.MaxValue;
            PROCESS_HANDLE_TABLE_ENTRY_INFO[] selfHandles;
            if (TryGetProcessHandles(currentProcess, out selfHandles))
            {
                for (int i = 0; i < selfHandles.Length; i++)
                {
                    if (selfHandles[i].HandleValue == expectedEvent)
                    {
                        eventTypeIndex = selfHandles[i].ObjectTypeIndex;
                        break;
                    }
                }
            }

            PROCESS_HANDLE_TABLE_ENTRY_INFO[] targetHandles;
            if (!TryGetProcessHandles(processHandle, out targetHandles))
            {
                return false;
            }
            for (int i = 0; i < targetHandles.Length; i++)
            {
                if (eventTypeIndex != UInt32.MaxValue &&
                    targetHandles[i].ObjectTypeIndex != eventTypeIndex)
                {
                    continue;
                }
                IntPtr duplicatedHandle;
                if (!DuplicateHandle(
                    processHandle,
                    targetHandles[i].HandleValue,
                    currentProcess,
                    out duplicatedHandle,
                    SYNCHRONIZE,
                    false,
                    0))
                {
                    continue;
                }
                try
                {
                    if (CompareObjectHandles(duplicatedHandle, expectedEvent))
                    {
                        return true;
                    }
                }
                finally
                {
                    CloseHandle(duplicatedHandle);
                }
            }
            return false;
        }
        finally
        {
            CloseHandle(expectedEvent);
        }
    }

    public static bool ProcessIdHoldsOwnershipMarker(int pid, string marker)
    {
        if (pid <= 0)
        {
            return false;
        }
        IntPtr process = OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_DUP_HANDLE, false, pid);
        if (process == IntPtr.Zero)
        {
            return false;
        }
        try
        {
            return ProcessHoldsOwnershipMarker(process, marker);
        }
        finally
        {
            CloseHandle(process);
        }
    }

    public static CampusProcessEntry[] GetProcessEntries()
    {
        var entries = new List<CampusProcessEntry>();
        IntPtr snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snapshot == new IntPtr(-1))
        {
            ThrowWin32("CreateToolhelp32Snapshot");
        }
        try
        {
            var nativeEntry = new PROCESSENTRY32W();
            nativeEntry.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
            if (!Process32FirstW(snapshot, ref nativeEntry))
            {
                int code = Marshal.GetLastWin32Error();
                if (code == ERROR_BROKEN_PIPE)
                {
                    return entries.ToArray();
                }
                ThrowWin32("Process32FirstW");
            }

            do
            {
                IntPtr process = OpenProcess(
                    PROCESS_QUERY_LIMITED_INFORMATION,
                    false,
                    nativeEntry.th32ProcessID);
                if (process == IntPtr.Zero)
                {
                    continue;
                }
                try
                {
                    FILETIME creation;
                    FILETIME exit;
                    FILETIME kernel;
                    FILETIME user;
                    if (!GetProcessTimes(process, out creation, out exit, out kernel, out user))
                    {
                        continue;
                    }
                    var executableName = new StringBuilder(32768);
                    uint executableLength = (uint)executableName.Capacity;
                    if (!QueryFullProcessImageName(
                        process,
                        0,
                        executableName,
                        ref executableLength))
                    {
                        continue;
                    }
                    long creationValue =
                        ((long)creation.dwHighDateTime << 32) | creation.dwLowDateTime;
                    entries.Add(new CampusProcessEntry
                    {
                        Pid = nativeEntry.th32ProcessID,
                        ParentPid = nativeEntry.th32ParentProcessID,
                        StartTimeUtc = DateTime.FromFileTimeUtc(creationValue)
                            .ToString("o"),
                        ExecutablePath = executableName.ToString(),
                        ProcessName = Path.GetFileNameWithoutExtension(
                            executableName.ToString())
                    });
                }
                finally
                {
                    CloseHandle(process);
                }
            }
            while (Process32NextW(snapshot, ref nativeEntry));
        }
        finally
        {
            CloseHandle(snapshot);
        }
        return entries.ToArray();
    }
}
'@
}
