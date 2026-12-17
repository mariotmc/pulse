use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char};
use std::mem::{size_of_val, zeroed};
use std::ptr;

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct Host {
    time: u64,
    frequency: f64,
    cores: u32,
    ticks: [u32; 4],
    memory: u64,
    disk: u64,
}

#[repr(C)]
struct App {
    pid: i32,
    main: i32,
    name: *const c_char,
}

#[repr(C)]
struct Transfer {
    pid: i32,
    bytes: u64,
}

type Metrics = [f64; 4];
const MISSING: f64 = f64::NAN;

#[derive(Clone, Copy)]
#[repr(C)]
struct Row {
    pid: i32,
    name: *const c_char,
    values: Metrics,
}

#[repr(C)]
struct Table {
    rows: *const Row,
    count: usize,
    apps: usize,
    totals: Metrics,
}

#[derive(Default)]
struct Process {
    start: u64,
    cpu: u64,
    memory: u64,
    disk: u64,
}

fn process(pid: i32) -> Option<Process> {
    let mut info: libc::rusage_info_v2 = unsafe { zeroed() };
    let result = unsafe {
        libc::proc_pid_rusage(pid, libc::RUSAGE_INFO_V2, ptr::from_mut(&mut info).cast())
    };
    (result == 0).then_some(Process {
        start: info.ri_proc_start_abstime,
        cpu: info.ri_user_time + info.ri_system_time,
        memory: info.ri_phys_footprint,
        disk: info.ri_diskio_bytesread + info.ri_diskio_byteswritten,
    })
}

fn coalition(pid: i32) -> u64 {
    const PROC_PIDCOALITIONINFO: i32 = 20;
    let mut ids = [0u64; 5];
    let size = size_of_val(&ids) as i32;
    let count =
        unsafe { libc::proc_pidinfo(pid, PROC_PIDCOALITIONINFO, 0, ids.as_mut_ptr().cast(), size) };
    if count == size { ids[0] } else { 0 }
}

fn process_name(pid: i32) -> CString {
    let mut path = [0u8; 4096];
    let n = unsafe { libc::proc_pidpath(pid, path.as_mut_ptr().cast(), path.len() as u32) };
    if n <= 0 {
        return CString::new(format!("Process {pid}")).unwrap();
    }
    let name = path[..n as usize].rsplit(|&c| c == b'/').next().unwrap();
    CString::new(String::from_utf8_lossy(name).as_bytes()).unwrap()
}

#[derive(Default)]
struct Sample {
    host: Host,
    processes: HashMap<i32, Process>,
}

impl Host {
    fn totals(&self, prior: &Host, seconds: f64, network: Option<f64>) -> Metrics {
        let ticks: [u32; 4] = std::array::from_fn(|i| self.ticks[i].wrapping_sub(prior.ticks[i]));
        let all = ticks.iter().map(|&n| n as u64).sum::<u64>();
        let cpu = if prior.ticks != [0; 4] && self.ticks != [0; 4] && all > 0 {
            100.0 * (all - ticks[2] as u64) as f64 / all as f64
        } else {
            MISSING
        };
        let disk = if prior.disk > 0 && self.disk >= prior.disk {
            (self.disk - prior.disk) as f64 / seconds
        } else {
            MISSING
        };
        let memory = if self.memory > 0 {
            self.memory as f64
        } else {
            MISSING
        };
        [cpu, memory, disk, network.unwrap_or(MISSING)]
    }
}

impl Process {
    fn metrics(&self, prior: Option<&Process>, host: &Host, seconds: f64) -> Metrics {
        let mut values = [MISSING, self.memory as f64, MISSING, MISSING];
        if let Some(old) = prior.filter(|old| old.start == self.start) {
            let capacity = host.frequency * seconds * f64::from(host.cores);
            values[0] = (100.0 * self.cpu.saturating_sub(old.cpu) as f64 / capacity).min(100.0);
            values[2] = self.disk.saturating_sub(old.disk) as f64 / seconds;
        }
        values
    }
}

struct Entry {
    pid: i32,
    name: CString,
    values: Metrics,
}

impl Entry {
    fn add(&mut self, values: Metrics) {
        for (sum, value) in self.values.iter_mut().zip(values) {
            if value.is_finite() {
                *sum = sum.max(0.0) + value;
            }
        }
    }

    fn row(&self) -> Row {
        Row {
            pid: self.pid,
            name: self.name.as_ptr(),
            values: self.values,
        }
    }
}

#[derive(Default)]
struct Monitor {
    previous: Sample,
    totals: Metrics,
    apps: Vec<Entry>,
    children: Vec<Entry>,
    rows: Vec<Row>,
}

impl Monitor {
    fn sample(&mut self, host: Host, running: &[App], traffic: Option<&[Transfer]>) {
        let old = &self.previous;
        let seconds = (host.time - old.host.time) as f64 / host.frequency;
        let rates = traffic.map(|items| {
            items
                .iter()
                .map(|item| (item.pid, item.bytes as f64 / seconds))
                .collect::<HashMap<_, _>>()
        });
        let network = rates.as_ref().map(|r| r.values().fold(0.0, |a, b| a + b));
        self.totals = host.totals(&old.host, seconds, network);
        self.apps.clear();
        self.children.clear();
        let mut owners = HashMap::new();
        let mut groups = HashMap::new();
        for app in running {
            let index = *owners.entry(app.main).or_insert_with(|| {
                self.apps.push(Entry {
                    pid: app.main,
                    name: unsafe { CStr::from_ptr(app.name) }.to_owned(),
                    values: [MISSING; 4],
                });
                self.apps.len() - 1
            });
            owners.insert(app.pid, index);
            let id = coalition(app.pid);
            if id > 1 {
                groups.insert(id, index);
            }
        }
        let count = unsafe { libc::proc_listallpids(ptr::null_mut(), 0) };
        let mut pids = vec![0; count.max(0) as usize + 64];
        let bytes = size_of_val(pids.as_slice()) as i32;
        let n = unsafe { libc::proc_listallpids(pids.as_mut_ptr().cast(), bytes) };
        pids.truncate(n.max(0) as usize);
        let mut processes = HashMap::with_capacity(pids.len());
        let mut system = Entry {
            pid: 0,
            name: c"System & background".to_owned(),
            values: [MISSING; 4],
        };
        for pid in pids.into_iter().filter(|&pid| pid > 0) {
            let mut values = [MISSING; 4];
            if let Some(proc) = process(pid) {
                values = proc.metrics(old.processes.get(&pid), &host, seconds);
                processes.insert(pid, proc);
            }
            if let Some(rates) = &rates {
                values[3] = *rates.get(&pid).unwrap_or(&0.0);
            }
            if let Some(&index) = owners.get(&pid).or_else(|| groups.get(&coalition(pid))) {
                self.apps[index].add(values);
            } else {
                system.add(values);
                self.children.push(Entry {
                    pid: -pid,
                    name: CString::default(),
                    values,
                });
            }
        }
        for i in [0, 1, 3] {
            if self.totals[i].is_finite() {
                let used: f64 = self
                    .apps
                    .iter()
                    .map(|app| app.values[i])
                    .filter(|v| v.is_finite())
                    .sum();
                system.values[i] = (self.totals[i] - used).max(0.0);
            }
        }
        self.apps.push(system);
        self.previous = Sample { host, processes };
    }

    fn table(&mut self, column: usize, ascending: bool, open: bool) -> Table {
        let compare = |a: &Entry, b: &Entry| {
            let order = if column == 0 {
                a.name
                    .as_bytes()
                    .iter()
                    .map(u8::to_ascii_lowercase)
                    .cmp(b.name.as_bytes().iter().map(u8::to_ascii_lowercase))
            } else {
                let (x, y) = (a.values[column - 1], b.values[column - 1]);
                if x.is_nan() != y.is_nan() {
                    return x.is_nan().cmp(&y.is_nan());
                }
                x.total_cmp(&y)
            };
            let directed = if ascending { order } else { order.reverse() };
            directed
                .then_with(|| a.name.cmp(&b.name))
                .then(a.pid.cmp(&b.pid))
        };
        self.apps.sort_unstable_by(compare);
        if open {
            for child in &mut self.children {
                if child.name.is_empty() {
                    child.name = process_name(-child.pid);
                }
            }
            self.children.sort_unstable_by(compare);
        }
        self.rows.clear();
        for entry in &self.apps {
            self.rows.push(entry.row());
            if entry.pid == 0 && open {
                self.rows.extend(self.children.iter().map(Entry::row));
            }
        }
        Table {
            rows: self.rows.as_ptr(),
            count: self.rows.len(),
            apps: self.apps.len() - 1,
            totals: self.totals,
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn new_monitor() -> Box<Monitor> {
    Box::default()
}

#[unsafe(no_mangle)]
extern "C" fn free_monitor(_: Box<Monitor>) {}

#[unsafe(no_mangle)]
extern "C" fn take_sample(
    monitor: &mut Monitor,
    host: Host,
    apps: *const App,
    count: usize,
    transfers: *const Transfer,
    length: usize,
) {
    let running = unsafe { std::slice::from_raw_parts(apps, count) };
    let traffic =
        (!transfers.is_null()).then(|| unsafe { std::slice::from_raw_parts(transfers, length) });
    monitor.sample(host, running, traffic);
}

#[unsafe(no_mangle)]
extern "C" fn sorted_table(
    monitor: &mut Monitor,
    column: usize,
    ascending: bool,
    open: bool,
) -> Table {
    monitor.table(column, ascending, open)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn helper_and_app_share_the_capacity_of_all_eight_cores() {
        let host = Host {
            frequency: 24_000_000.0,
            cores: 8,
            ..Host::default()
        };
        let prior = Process {
            start: 6,
            cpu: 1_000_000,
            disk: 400,
            memory: 300,
        };
        let main = Process {
            start: 6,
            cpu: 37_000_000,
            disk: 1000,
            memory: 50,
        };
        let helper = Process {
            start: 6,
            cpu: 19_000_000,
            disk: 700,
            memory: 100,
        };
        let mut app = Entry {
            pid: 55,
            name: c"Editor".to_owned(),
            values: [MISSING; 4],
        };
        app.add(main.metrics(Some(&prior), &host, 1.5));
        assert_eq!(app.values[0], 12.5);
        app.add(helper.metrics(Some(&prior), &host, 1.5));
        assert_eq!(&app.values[..3], &[18.75, 150.0, 600.0]);
        assert!(app.values[3].is_nan());
    }

    #[test]
    fn no_lifetime_rates_on_launch_or_pid_reuse() {
        let proc = Process {
            start: 42,
            cpu: 123,
            memory: 200,
            disk: 999,
        };
        for previous in [None, Some(&Process::default())] {
            let values = proc.metrics(previous, &Host::default(), 1.0);
            assert!(values[0].is_nan() && values[2].is_nan());
            assert_eq!(values[1], 200.0);
        }
    }

    #[test]
    fn whole_machine_counts_busy_ticks_across_counter_wrap() {
        let old = Host {
            ticks: [u32::MAX - 2, 9, 1, 0],
            disk: 400,
            ..Host::default()
        };
        let now = Host {
            ticks: [0, 11, 16, 0],
            disk: 1000,
            memory: 101,
            ..Host::default()
        };
        assert_eq!(now.totals(&old, 2.0, Some(7.0)), [25.0, 101.0, 300.0, 7.0]);
    }

    #[test]
    fn expanding_keeps_children_sorted_inside_their_group_and_totals_unchanged() {
        let entry = |pid, cpu| Entry {
            pid,
            name: CString::new(pid.to_string()).unwrap(),
            values: [cpu; 4],
        };
        let mut monitor = Monitor {
            apps: vec![entry(10, 6.0), entry(0, 10.0), entry(20, 20.0)],
            children: vec![entry(-1, MISSING), entry(-2, 2.0), entry(-3, 8.0)],
            totals: [36.0; 4],
            ..Monitor::default()
        };
        let mut order = |column, asc, open| {
            let table = monitor.table(column, asc, open);
            assert_eq!(table.totals[0], 36.0);
            assert_eq!(table.apps, 2);
            monitor.rows.iter().map(|r| r.pid).collect::<Vec<_>>()
        };
        assert_eq!(order(1, false, false), [20, 0, 10]);
        assert_eq!(order(1, false, true), [20, 0, -3, -2, -1, 10]);
        assert_eq!(order(1, true, true), [10, 0, -2, -3, -1, 20]);
        assert_eq!(order(0, true, false), [0, 10, 20]);
    }
}
