// SPDX-License-Identifier: GPL-2.0
/*
 * Reconstructed from stock Xiaomi 17T (chagall) HyperOS 4 simtray.ko
 * Compatible with Linux 6.6 and Linux 6.12 (void remove callback).
 */

#include <linux/device.h>
#include <linux/gpio.h>
#include <linux/init.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_gpio.h>
#include <linux/platform_device.h>
#include <linux/slab.h>
#include <linux/sysfs.h>
#include <linux/version.h>

struct simtray_data {
	struct device *dev;
	int status_gpio;
};

static ssize_t simtray_status_show(struct device *dev,
				   struct device_attribute *attr, char *buf)
{
	struct simtray_data *data = dev_get_drvdata(dev);
	int val = gpio_get_value(data->status_gpio);

	return scnprintf(buf, PAGE_SIZE, "%d\n", val);
}

static DEVICE_ATTR(status, 0444, simtray_status_show, NULL);

static int simtray_probe(struct platform_device *pdev)
{
	struct simtray_data *data;
	int ret;

	pr_info("%s enter\n", __func__);

	data = devm_kzalloc(&pdev->dev, sizeof(*data), GFP_KERNEL);
	if (!data)
		return -ENOMEM;

	data->status_gpio = of_get_named_gpio(pdev->dev.of_node, "status-gpio", 0);
	if (data->status_gpio < 0)
		return -EINVAL;

	ret = sysfs_create_file(&pdev->dev.kobj, &dev_attr_status.attr);
	if (ret < 0) {
		dev_err(&pdev->dev, "Failed to create sysfs node.\n");
		return -EINVAL;
	}

	data->dev = &pdev->dev;
	platform_set_drvdata(pdev, data);
	return 0;
}

#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 11, 0)
static void simtray_remove(struct platform_device *pdev)
{
	sysfs_remove_file(&pdev->dev.kobj, &dev_attr_status.attr);
}
#else
static int simtray_remove(struct platform_device *pdev)
{
	sysfs_remove_file(&pdev->dev.kobj, &dev_attr_status.attr);
	return 0;
}
#endif

static const struct of_device_id simtray_of_match[] = {
	{ .compatible = "xiaomi,simtray-status" },
	{ }
};
MODULE_DEVICE_TABLE(of, simtray_of_match);

static struct platform_driver simtray_status_driver = {
	.driver = {
		.name = "simtray-status",
		.of_match_table = simtray_of_match,
	},
	.probe = simtray_probe,
	.remove = simtray_remove,
};

module_platform_driver(simtray_status_driver);

MODULE_AUTHOR("Tao Jun <taojun@xiaomi.com>");
MODULE_DESCRIPTION("Xiaomi SIM tray status");
MODULE_LICENSE("GPL");
