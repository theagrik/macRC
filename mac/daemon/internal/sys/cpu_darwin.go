package sys

/*
#include <mach/mach.h>
#include <mach/host_info.h>
static int macrc_cpu(unsigned long long *out) {
    host_cpu_load_info_data_t info;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t result = host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&info, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (result != KERN_SUCCESS) return -1;
    for (int i = 0; i < CPU_STATE_MAX; i++) out[i] = info.cpu_ticks[i];
    return 0;
}
*/
import "C"
import "sync"

var cpuMu sync.Mutex
var previousCPU [4]uint64
var cpuInitialized bool

func cpuPercent() *float64 {
	cpuMu.Lock()
	defer cpuMu.Unlock()
	var raw [4]C.ulonglong
	if C.macrc_cpu(&raw[0]) != 0 {
		return nil
	}
	current := [4]uint64{uint64(raw[0]), uint64(raw[1]), uint64(raw[2]), uint64(raw[3])}
	old := previousCPU
	previousCPU = current
	if !cpuInitialized {
		cpuInitialized = true
		return nil
	}
	delta := [4]uint64{}
	var total uint64
	for i := range current {
		if current[i] < old[i] {
			return nil
		}
		delta[i] = current[i] - old[i]
		total += delta[i]
	}
	if total == 0 {
		return nil
	}
	value := 100 * (1 - float64(delta[2])/float64(total))
	return &value
}
