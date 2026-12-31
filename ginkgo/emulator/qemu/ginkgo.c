/*
 * Minimal QEMU machine model for Xiaomi Redmi Note 8 / 8T (ginkgo, SM6125).
 *
 * Bring-up skeleton: 8x Cortex-A53 (v0; real SoC is 4x A73 + 4x A53),
 * 0x80000000 RAM, GICv3 at the trinket addresses (GICD 0x0f200000,
 * GICR 0x0f300000), arch timer + QEMU PSCI via HVC, and -kernel/-dtb/-initrd
 * loading through arm_load_kernel(). Peripheral devices (GENI UART, UFS,
 * SPMI, clocks, display, modem) are not modelled yet.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include "qemu/osdep.h"
#include "qapi/error.h"
#include "qobject/qlist.h"
#include "qemu/units.h"
#include "qemu/error-report.h"
#include "system/address-spaces.h"
#include "system/system.h"
#include "hw/boards.h"
#include "hw/char/pl011.h"
#include "hw/sysbus.h"
#include "hw/arm/boot.h"
#include "hw/arm/bsa.h"
#include "hw/arm/machines-qom.h"
#include "hw/core/cpu.h"
#include "hw/intc/arm_gicv3_common.h"
#include "hw/qdev-properties.h"
#include "target/arm/cpu.h"
#include "target/arm/gtimer.h"

#define GINKGO_RAM_BASE       0x80000000ULL
#define GINKGO_GICD_BASE       0x0f200000ULL
#define GINKGO_GICR_BASE       0x0f300000ULL
#define GINKGO_NUM_SPI         512
#define GINKGO_MAX_CPUS        8
#define GINKGO_GIC_INTERNAL    32
#define GINKGO_VIRTIO_BASE     0x0a000000ULL
#define GINKGO_VIRTIO_SIZE     0x1000ULL
#define GINKGO_VIRTIO_COUNT    8
#define GINKGO_VIRTIO_IRQ      16

typedef struct GinkgoMachineState {
    MachineState parent_obj;
    DeviceState *gic;
    struct arm_boot_info *binfo;
} GinkgoMachineState;

#define TYPE_GINKGO_MACHINE MACHINE_TYPE_NAME("ginkgo")
DECLARE_INSTANCE_CHECKER(GinkgoMachineState, GINKGO_MACHINE,
                         TYPE_GINKGO_MACHINE)

static void ginkgo_init(MachineState *machine)
{
    GinkgoMachineState *gms = GINKGO_MACHINE(machine);
    MemoryRegion *sysmem = get_system_memory();
    unsigned int smp_cpus = machine->smp.cpus;
    unsigned int i;
    SysBusDevice *gicbusdev;
    struct arm_boot_info *binfo;

    if (smp_cpus < 1 || smp_cpus > GINKGO_MAX_CPUS) {
        error_report("ginkgo: smp cpus must be 1..%d", GINKGO_MAX_CPUS);
        exit(1);
    }

    memory_region_add_subregion(sysmem, GINKGO_RAM_BASE, machine->ram);

    /* v0 CPU cluster: homogeneous Cortex-A53, affinities 0..7. */
    for (i = 0; i < smp_cpus; i++) {
        Object *cpuobj = object_new(ARM_CPU_TYPE_NAME("cortex-a53"));
        CPUState *cs = CPU(cpuobj);

        object_property_set_int(cpuobj, "mp-affinity", i, &error_fatal);
        object_property_set_bool(cpuobj, "has_el3", false, &error_abort);
        if (object_property_find(cpuobj, "has_el2")) {
            object_property_set_bool(cpuobj, "has_el2", false, &error_abort);
        }
        cs->cpu_index = i;
        object_property_set_link(cpuobj, "memory", OBJECT(sysmem), &error_abort);
        qdev_realize(DEVICE(cpuobj), NULL, &error_fatal);
        object_unref(cpuobj);
    }

    /* GICv3 at the trinket/SM6125 addresses. */
    gms->gic = qdev_new(gicv3_class_name());
    qdev_prop_set_uint32(gms->gic, "revision", 3);
    qdev_prop_set_uint32(gms->gic, "num-cpu", smp_cpus);
    qdev_prop_set_uint32(gms->gic, "num-irq", GINKGO_NUM_SPI + GINKGO_GIC_INTERNAL);
    qdev_prop_set_bit(gms->gic, "has-security-extensions", false);
    {
        QList *redist_region_count = qlist_new();
        qlist_append_int(redist_region_count, smp_cpus);
        qdev_prop_set_array(gms->gic, "redist-region-count", redist_region_count);
    }
    gicbusdev = SYS_BUS_DEVICE(gms->gic);
    sysbus_realize_and_unref(gicbusdev, &error_fatal);
    sysbus_mmio_map(gicbusdev, 0, GINKGO_GICD_BASE);
    sysbus_mmio_map(gicbusdev, 1, GINKGO_GICR_BASE);

    /* Wire generic-timer PPIs + maintenance IRQ + CPU IRQ/FIQ lines. */
    for (i = 0; i < smp_cpus; i++) {
        DeviceState *cpudev = DEVICE(qemu_get_cpu(i));
        int intidbase = GINKGO_NUM_SPI + i * GINKGO_GIC_INTERNAL;
        const int timer_irq[] = {
            [GTIMER_PHYS] = ARCH_TIMER_NS_EL1_IRQ,
            [GTIMER_VIRT] = ARCH_TIMER_VIRT_IRQ,
            [GTIMER_HYP] = ARCH_TIMER_NS_EL2_IRQ,
            [GTIMER_SEC] = ARCH_TIMER_S_EL1_IRQ,
            [GTIMER_HYPVIRT] = ARCH_TIMER_NS_EL2_VIRT_IRQ,
        };
        unsigned int irq;

        for (irq = 0; irq < ARRAY_SIZE(timer_irq); irq++) {
            qdev_connect_gpio_out(cpudev, irq,
                                  qdev_get_gpio_in(gms->gic, intidbase + timer_irq[irq]));
        }
        qdev_connect_gpio_out_named(cpudev, "gicv3-maintenance-interrupt", 0,
                                    qdev_get_gpio_in(gms->gic,
                                                     intidbase + ARCH_GIC_MAINT_IRQ));
        sysbus_connect_irq(gicbusdev, i, qdev_get_gpio_in(cpudev, ARM_CPU_IRQ));
        sysbus_connect_irq(gicbusdev, i + smp_cpus,
                           qdev_get_gpio_in(cpudev, ARM_CPU_FIQ));
        sysbus_connect_irq(gicbusdev, i + 2 * smp_cpus,
                           qdev_get_gpio_in(cpudev, ARM_CPU_VIRQ));
        sysbus_connect_irq(gicbusdev, i + 3 * smp_cpus,
                           qdev_get_gpio_in(cpudev, ARM_CPU_VFIQ));
    }

    /*
     * Debug-only PL011 at 0x09000000 (SPI 1). The real ginkgo console is a
     * GENI UART at 0x4a90000; this PL011 is for a debug kernel built with
     * CONFIG_SERIAL_AMBA_PL011_CONSOLE so early boot logs are observable.
     */
    pl011_create(0x09000000ULL, qdev_get_gpio_in(gms->gic, 1), serial_hd(0));

    /*
     * Virtio-MMIO transports (SPI 16..23) at 0x0a000000 + n*0x1000.
     * Debug-kernel storage path: -device virtio-blk-device,drive=...; the real
     * ginkgo uses eMMC (SDCC) and UFS, neither of which is modelled yet.
     */
    for (i = 0; i < GINKGO_VIRTIO_COUNT; i++) {
        sysbus_create_simple("virtio-mmio", GINKGO_VIRTIO_BASE + i * GINKGO_VIRTIO_SIZE,
                             qdev_get_gpio_in(gms->gic, GINKGO_VIRTIO_IRQ + i));
    }

    binfo = g_new0(struct arm_boot_info, 1);
    gms->binfo = binfo;
    binfo->ram_size = machine->ram_size;
    binfo->loader_start = GINKGO_RAM_BASE;
    binfo->board_id = 0;
    binfo->psci_conduit = QEMU_PSCI_CONDUIT_HVC;
    arm_load_kernel(ARM_CPU(first_cpu), machine, binfo);
}

static void ginkgo_machine_class_init(ObjectClass *oc, const void *data)
{
    MachineClass *mc = MACHINE_CLASS(oc);

    mc->desc = "Xiaomi Redmi Note 8/8T (ginkgo / SM6125) bring-up machine";
    mc->init = ginkgo_init;
    mc->max_cpus = GINKGO_MAX_CPUS;
    mc->default_cpus = GINKGO_MAX_CPUS;
    mc->default_ram_size = 4 * GiB;
    mc->default_ram_id = "ginkgo.ram";
    mc->default_cpu_type = ARM_CPU_TYPE_NAME("cortex-a53");
    mc->no_parallel = 1;
    mc->no_floppy = 1;
    mc->no_cdrom = 1;
}

static const TypeInfo ginkgo_machine_type = {
    .name = TYPE_GINKGO_MACHINE,
    .parent = TYPE_MACHINE,
    .instance_size = sizeof(GinkgoMachineState),
    .class_init = ginkgo_machine_class_init,
    .interfaces = aarch64_machine_interfaces,
};

static void ginkgo_machine_register_types(void)
{
    type_register_static(&ginkgo_machine_type);
}

type_init(ginkgo_machine_register_types)
