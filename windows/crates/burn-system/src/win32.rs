//! Native Win32 system telemetry probes.
//!
//! Uses lightweight OS APIs directly (`GetSystemTimes`, `GlobalMemoryStatusEx`,
//! `GetDiskFreeSpaceExW`, `GetIfTable2`, `GetSystemPowerStatus` + battery IOCTLs, and
//! `CreateToolhelp32Snapshot` + `GetProcessMemoryInfo` / `GetProcessTimes`).
//! Never reads process command lines, environment variables, or window titles.

use crate::calc::{
    BatteryBasic, BatteryDetails, CpuTimes, NetCounters, ProcessSample, battery_health_percent, disk_reading,
    memory_reading, parse_power_status,
};
use crate::model::{Disk, Memory};
use crate::sampler::SystemProbe;
use std::ffi::c_void;
use std::mem::size_of;
use windows::Win32::Devices::DeviceAndDriverInstallation::{
    DIGCF_DEVICEINTERFACE, DIGCF_PRESENT, HDEVINFO, SP_DEVICE_INTERFACE_DATA, SP_DEVICE_INTERFACE_DETAIL_DATA_W,
    SetupDiDestroyDeviceInfoList, SetupDiEnumDeviceInterfaces, SetupDiGetClassDevsW, SetupDiGetDeviceInterfaceDetailW,
};
use windows::Win32::Foundation::{CloseHandle, FILETIME, GENERIC_READ, HANDLE, INVALID_HANDLE_VALUE};
use windows::Win32::NetworkManagement::IpHelper::{
    FreeMibTable, GetIfTable2, IF_TYPE_ETHERNET_CSMACD, IF_TYPE_IEEE80211, MIB_IF_TABLE2,
};
use windows::Win32::NetworkManagement::Ndis::IfOperStatusUp;
use windows::Win32::Storage::FileSystem::{
    CreateFileW, FILE_ATTRIBUTE_NORMAL, FILE_SHARE_READ, FILE_SHARE_WRITE, GetDiskFreeSpaceExW, OPEN_EXISTING,
};
use windows::Win32::System::Diagnostics::ToolHelp::{
    CreateToolhelp32Snapshot, PROCESSENTRY32W, Process32FirstW, Process32NextW, TH32CS_SNAPPROCESS,
};
use windows::Win32::System::IO::DeviceIoControl;
use windows::Win32::System::Power::{
    BATTERY_INFORMATION, BATTERY_QUERY_INFORMATION, BATTERY_SYSTEM_BATTERY, BatteryInformation, GUID_DEVICE_BATTERY,
    GetSystemPowerStatus, IOCTL_BATTERY_QUERY_INFORMATION, IOCTL_BATTERY_QUERY_TAG, SYSTEM_POWER_STATUS,
};
use windows::Win32::System::ProcessStatus::{
    GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS, PROCESS_MEMORY_COUNTERS_EX, PROCESS_MEMORY_COUNTERS_EX2,
};
use windows::Win32::System::SystemInformation::{GetSystemWindowsDirectoryW, GlobalMemoryStatusEx, MEMORYSTATUSEX};
use windows::Win32::System::Threading::{
    GetProcessTimes, GetSystemTimes, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows::core::PCWSTR;

/// RAII wrapper for a Win32 `HANDLE` so handles cannot leak on early returns.
struct OwnedHandle(HANDLE);

impl OwnedHandle {
    fn new(handle: HANDLE) -> Option<Self> {
        if handle.is_invalid() || handle == INVALID_HANDLE_VALUE { None } else { Some(Self(handle)) }
    }

    fn raw(&self) -> HANDLE {
        self.0
    }
}

impl Drop for OwnedHandle {
    fn drop(&mut self) {
        unsafe {
            let _ = CloseHandle(self.0);
        }
    }
}

/// RAII wrapper for `HDEVINFO` returned by `SetupDiGetClassDevsW`.
struct OwnedDevInfo(HDEVINFO);

impl Drop for OwnedDevInfo {
    fn drop(&mut self) {
        unsafe {
            let _ = SetupDiDestroyDeviceInfoList(self.0);
        }
    }
}

/// RAII wrapper for `MIB_IF_TABLE2` allocated by `GetIfTable2`.
struct OwnedIfTable(*mut MIB_IF_TABLE2);

impl Drop for OwnedIfTable {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe {
                FreeMibTable(self.0 as *const c_void);
            }
        }
    }
}

#[derive(Default)]
pub struct Win32Probe;

impl SystemProbe for Win32Probe {
    fn cpu_times(&mut self) -> Option<CpuTimes> {
        read_cpu_times()
    }

    fn memory(&mut self) -> Option<Memory> {
        read_memory()
    }

    fn disk(&mut self) -> Option<Disk> {
        read_system_disk()
    }

    fn network_counters(&mut self) -> Option<NetCounters> {
        read_network_counters()
    }

    fn battery_basic(&mut self) -> Option<BatteryBasic> {
        read_battery_basic()
    }

    fn battery_details(&mut self) -> BatteryDetails {
        read_battery_details()
    }

    fn processes(&mut self) -> Option<Vec<ProcessSample>> {
        read_processes()
    }
}

fn filetime_to_u64(ft: FILETIME) -> u64 {
    ((u64::from(ft.dwHighDateTime)) << 32) | u64::from(ft.dwLowDateTime)
}

fn wide_null_terminated(s: &[u16]) -> String {
    let end = s.iter().position(|&c| c == 0).unwrap_or(s.len());
    String::from_utf16_lossy(&s[..end])
}

fn read_cpu_times() -> Option<CpuTimes> {
    let mut idle = FILETIME::default();
    let mut kernel = FILETIME::default();
    let mut user = FILETIME::default();
    unsafe { GetSystemTimes(Some(&mut idle), Some(&mut kernel), Some(&mut user)) }.ok()?;
    Some(CpuTimes { idle: filetime_to_u64(idle), kernel: filetime_to_u64(kernel), user: filetime_to_u64(user) })
}

fn read_memory() -> Option<Memory> {
    let mut status = MEMORYSTATUSEX { dwLength: size_of::<MEMORYSTATUSEX>() as u32, ..Default::default() };
    unsafe { GlobalMemoryStatusEx(&mut status) }.ok()?;
    memory_reading(status.ullTotalPhys, status.ullAvailPhys)
}

fn system_drive_root_wide() -> Vec<u16> {
    let mut buf = [0u16; 260];
    let len = unsafe { GetSystemWindowsDirectoryW(Some(&mut buf)) } as usize;
    if len >= 2 && len <= buf.len() && buf[1] == b':' as u16 {
        return vec![buf[0], b':' as u16, b'\\' as u16, 0];
    }
    if let Ok(drive) = std::env::var("SystemDrive") {
        let mut wide: Vec<u16> = drive.encode_utf16().collect();
        if !wide.ends_with(&[b'\\' as u16]) {
            wide.push(b'\\' as u16);
        }
        wide.push(0);
        return wide;
    }
    vec![b'C' as u16, b':' as u16, b'\\' as u16, 0]
}

fn read_system_disk() -> Option<Disk> {
    let root = system_drive_root_wide();
    let mut free_available: u64 = 0;
    let mut total_bytes: u64 = 0;
    unsafe { GetDiskFreeSpaceExW(PCWSTR(root.as_ptr()), Some(&mut free_available), Some(&mut total_bytes), None) }
        .ok()?;
    disk_reading(total_bytes, free_available)
}

fn read_network_counters() -> Option<NetCounters> {
    let mut table_ptr: *mut MIB_IF_TABLE2 = std::ptr::null_mut();
    let status = unsafe { GetIfTable2(&mut table_ptr) };
    if status.is_err() || table_ptr.is_null() {
        return None;
    }
    let _guard = OwnedIfTable(table_ptr);

    // MIB_IF_ROW2_0 bitfield layout: bit 0 = HardwareInterface, bit 1 = FilterInterface.
    const HARDWARE_INTERFACE_BIT: u8 = 0x01;
    const FILTER_INTERFACE_BIT: u8 = 0x02;

    let mut down: u64 = 0;
    let mut up: u64 = 0;
    let mut matched_any = false;

    unsafe {
        let count = (*table_ptr).NumEntries as usize;
        let rows = std::slice::from_raw_parts((*table_ptr).Table.as_ptr(), count);
        for row in rows {
            let is_ether_or_wifi = row.Type == IF_TYPE_ETHERNET_CSMACD || row.Type == IF_TYPE_IEEE80211;
            let flags = row.InterfaceAndOperStatusFlags._bitfield;
            let is_hardware = (flags & HARDWARE_INTERFACE_BIT) != 0;
            let is_filter = (flags & FILTER_INTERFACE_BIT) != 0;
            if is_ether_or_wifi && is_hardware && !is_filter && row.OperStatus == IfOperStatusUp {
                down = down.wrapping_add(row.InOctets);
                up = up.wrapping_add(row.OutOctets);
                matched_any = true;
            }
        }
    }

    if matched_any { Some(NetCounters { down, up }) } else { None }
}

fn read_battery_basic() -> Option<BatteryBasic> {
    let mut status = SYSTEM_POWER_STATUS::default();
    unsafe { GetSystemPowerStatus(&mut status) }.ok()?;
    parse_power_status(status.ACLineStatus, status.BatteryFlag, status.BatteryLifePercent, status.BatteryLifeTime)
}

fn read_battery_details() -> BatteryDetails {
    let dev_info = match unsafe {
        SetupDiGetClassDevsW(Some(&GUID_DEVICE_BATTERY), PCWSTR::null(), None, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE)
    } {
        Ok(handle) => OwnedDevInfo(handle),
        Err(_) => return BatteryDetails::default(),
    };

    let mut total_designed: u64 = 0;
    let mut total_full: u64 = 0;
    let mut max_cycles: Option<u32> = None;

    let mut index: u32 = 0;
    loop {
        let mut iface =
            SP_DEVICE_INTERFACE_DATA { cbSize: size_of::<SP_DEVICE_INTERFACE_DATA>() as u32, ..Default::default() };
        let enum_ok =
            unsafe { SetupDiEnumDeviceInterfaces(dev_info.0, None, &GUID_DEVICE_BATTERY, index, &mut iface) }.is_ok();
        if !enum_ok {
            break;
        }
        index += 1;

        let mut required_bytes: u32 = 0;
        let _ =
            unsafe { SetupDiGetDeviceInterfaceDetailW(dev_info.0, &iface, None, 0, Some(&mut required_bytes), None) };
        if required_bytes < size_of::<SP_DEVICE_INTERFACE_DETAIL_DATA_W>() as u32 {
            continue;
        }

        // Allocate aligned u32 buffer large enough for the variable-length UTF-16 DevicePath.
        let word_count = (required_bytes as usize).div_ceil(size_of::<u32>());
        let mut storage = vec![0u32; word_count];
        let detail_ptr = storage.as_mut_ptr() as *mut SP_DEVICE_INTERFACE_DETAIL_DATA_W;
        unsafe {
            (*detail_ptr).cbSize = size_of::<SP_DEVICE_INTERFACE_DETAIL_DATA_W>() as u32;
        }
        let detail_ok = unsafe {
            SetupDiGetDeviceInterfaceDetailW(dev_info.0, &iface, Some(detail_ptr), required_bytes, None, None)
        }
        .is_ok();
        if !detail_ok {
            continue;
        }

        let path_ptr = unsafe { std::ptr::addr_of!((*detail_ptr).DevicePath) as *const u16 };
        let Ok(raw_handle) = (unsafe {
            CreateFileW(
                PCWSTR(path_ptr),
                GENERIC_READ.0,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                None,
                OPEN_EXISTING,
                FILE_ATTRIBUTE_NORMAL,
                None,
            )
        }) else {
            continue;
        };
        let Some(handle) = OwnedHandle::new(raw_handle) else { continue };

        let wait_timeout: u32 = 0;
        let mut tag: u32 = 0;
        let mut returned: u32 = 0;
        let tag_ok = unsafe {
            DeviceIoControl(
                handle.raw(),
                IOCTL_BATTERY_QUERY_TAG,
                Some(&wait_timeout as *const u32 as *const c_void),
                size_of::<u32>() as u32,
                Some(&mut tag as *mut u32 as *mut c_void),
                size_of::<u32>() as u32,
                Some(&mut returned),
                None,
            )
        }
        .is_ok();
        if !tag_ok || tag == 0 {
            continue;
        }

        let query = BATTERY_QUERY_INFORMATION { BatteryTag: tag, InformationLevel: BatteryInformation, AtRate: 0 };
        let mut info = BATTERY_INFORMATION::default();
        let info_ok = unsafe {
            DeviceIoControl(
                handle.raw(),
                IOCTL_BATTERY_QUERY_INFORMATION,
                Some(&query as *const BATTERY_QUERY_INFORMATION as *const c_void),
                size_of::<BATTERY_QUERY_INFORMATION>() as u32,
                Some(&mut info as *mut BATTERY_INFORMATION as *mut c_void),
                size_of::<BATTERY_INFORMATION>() as u32,
                Some(&mut returned),
                None,
            )
        }
        .is_ok();
        if !info_ok || (info.Capabilities & BATTERY_SYSTEM_BATTERY) == 0 {
            continue;
        }

        if info.DesignedCapacity > 0 && info.FullChargedCapacity > 0 {
            total_designed = total_designed.saturating_add(u64::from(info.DesignedCapacity));
            total_full = total_full.saturating_add(u64::from(info.FullChargedCapacity));
        }
        if info.CycleCount > 0 {
            max_cycles = Some(max_cycles.map_or(info.CycleCount, |prev| prev.max(info.CycleCount)));
        }
    }

    let health = if total_designed > 0 && total_full > 0 {
        let designed_u32 = u32::try_from(total_designed).unwrap_or(u32::MAX);
        let full_u32 = u32::try_from(total_full).unwrap_or(u32::MAX);
        battery_health_percent(full_u32, designed_u32)
    } else {
        None
    };

    BatteryDetails { health, cycles: max_cycles }
}

fn read_process_memory(handle: HANDLE) -> Option<u64> {
    let mut ex2 =
        PROCESS_MEMORY_COUNTERS_EX2 { cb: size_of::<PROCESS_MEMORY_COUNTERS_EX2>() as u32, ..Default::default() };
    let ex2_ok = unsafe {
        GetProcessMemoryInfo(
            handle,
            (&mut ex2 as *mut PROCESS_MEMORY_COUNTERS_EX2).cast::<PROCESS_MEMORY_COUNTERS>(),
            ex2.cb,
        )
    }
    .is_ok();
    if ex2_ok && ex2.PrivateWorkingSetSize > 0 {
        return Some(ex2.PrivateWorkingSetSize as u64);
    }

    let mut ex =
        PROCESS_MEMORY_COUNTERS_EX { cb: size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32, ..Default::default() };
    let ex_ok = unsafe {
        GetProcessMemoryInfo(
            handle,
            (&mut ex as *mut PROCESS_MEMORY_COUNTERS_EX).cast::<PROCESS_MEMORY_COUNTERS>(),
            ex.cb,
        )
    }
    .is_ok();
    if ex_ok {
        return Some(ex.WorkingSetSize as u64);
    }
    None
}

fn read_processes() -> Option<Vec<ProcessSample>> {
    let snapshot_handle = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) }.ok()?;
    let snapshot = OwnedHandle::new(snapshot_handle)?;

    let mut entry = PROCESSENTRY32W { dwSize: size_of::<PROCESSENTRY32W>() as u32, ..Default::default() };
    if unsafe { Process32FirstW(snapshot.raw(), &mut entry) }.is_err() {
        return None;
    }

    let mut samples = Vec::with_capacity(128);
    loop {
        let pid = entry.th32ProcessID;
        if pid > 0
            && let Ok(raw_proc) = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) }
            && let Some(proc_handle) = OwnedHandle::new(raw_proc)
            && let Some(memory) = read_process_memory(proc_handle.raw())
        {
            let mut creation = FILETIME::default();
            let mut exit = FILETIME::default();
            let mut kernel = FILETIME::default();
            let mut user = FILETIME::default();
            let times = unsafe { GetProcessTimes(proc_handle.raw(), &mut creation, &mut exit, &mut kernel, &mut user) }
                .ok()
                .map(|()| {
                    let created = filetime_to_u64(creation);
                    let cpu = filetime_to_u64(kernel).saturating_add(filetime_to_u64(user));
                    (created, cpu)
                });

            samples.push(ProcessSample {
                pid,
                exe_name: wide_null_terminated(&entry.szExeFile),
                memory,
                creation_100ns: times.map(|(c, _)| c),
                cpu_100ns: times.map(|(_, t)| t),
            });
        }

        if unsafe { Process32NextW(snapshot.raw(), &mut entry) }.is_err() {
            break;
        }
    }

    Some(samples)
}
