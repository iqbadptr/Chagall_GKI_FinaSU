// SPDX-License-Identifier: GPL-2.0
/*
 * Reconstructed Xiaomi Fingerprint driver (xiaomi_spi_tee.ko) for chagall (MT6899)
 * Ported to Linux 6.12 (android16-6.12) from stock HyperOS 4 xiaomi_spi_tee.ko RE.
 */

#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/fs.h>
#include <linux/cdev.h>
#include <linux/device.h>
#include <linux/platform_device.h>
#include <linux/of.h>
#include <linux/of_gpio.h>
#include <linux/gpio/consumer.h>
#include <linux/interrupt.h>
#include <linux/irq.h>
#include <linux/input.h>
#include <linux/regulator/consumer.h>
#include <linux/pinctrl/consumer.h>
#include <linux/delay.h>
#include <linux/uaccess.h>
#include <linux/mutex.h>
#include <linux/workqueue.h>
#include <linux/netlink.h>
#include <net/sock.h>
#include <linux/skbuff.h>
#include <linux/notifier.h>

#define FP_DEV_NAME		"xiaomi-fp"
#define FP_CLASS_NAME		"xiaomi-fp"
#define FP_IOC_MAGIC		'g'

#define FP_IOC_INIT			_IOR(FP_IOC_MAGIC, 0, u8)
#define FP_IOC_EXIT			_IO(FP_IOC_MAGIC, 1)
#define FP_IOC_RESET			_IO(FP_IOC_MAGIC, 2)
#define FP_IOC_ENABLE_IRQ		_IO(FP_IOC_MAGIC, 3)
#define FP_IOC_DISABLE_IRQ		_IO(FP_IOC_MAGIC, 4)
#define FP_IOC_ENABLE_SPI_CLK		_IOW(FP_IOC_MAGIC, 5, u32)
#define FP_IOC_DISABLE_SPI_CLK		_IO(FP_IOC_MAGIC, 6)
#define FP_IOC_ENABLE_POWER		_IO(FP_IOC_MAGIC, 7)
#define FP_IOC_DISABLE_POWER		_IO(FP_IOC_MAGIC, 8)
#define FP_IOC_INPUT_KEY_EVENT		_IOW(FP_IOC_MAGIC, 9, struct fp_key)
#define FP_IOC_ENTER_SLEEP_MODE		_IO(FP_IOC_MAGIC, 10)
#define FP_IOC_GET_FW_INFO		_IOR(FP_IOC_MAGIC, 11, u8)
#define FP_IOC_REMOVE			_IO(FP_IOC_MAGIC, 12)
#define FP_IOC_CHIP_INFO		_IOW(FP_IOC_MAGIC, 13, u8)
#define FP_IOC_REQUEST_RESOURCE		_IO(FP_IOC_MAGIC, 14)
#define FP_IOC_RELEASE_RESOURCE		_IO(FP_IOC_MAGIC, 15)
#define FP_IOC_RESET_OUT_LOW		_IO(FP_IOC_MAGIC, 16)
#define FP_IOC_RESET_TIME_MS		_IOW(FP_IOC_MAGIC, 17, struct fp_rst_time)
#define FP_IOC_DEV_INFO			_IOW(FP_IOC_MAGIC, 43, u8)

#define FP_NETLINK_IRQ			1
#define FP_NETLINK_SCREEN_OFF		2
#define FP_NETLINK_SCREEN_ON		3

struct fp_key {
	u32 key;
	u32 value;
};

struct fp_rst_time {
	u32 low_time;
	u32 high_time;
};

struct fp_device {
	dev_t devt;
	struct cdev cdev;
	struct class *class;
	struct device *device;
	struct platform_device *pdev;
	struct input_dev *input;
	struct sock *nl_sk;
	struct pinctrl *pinctrl;
	struct pinctrl_state *pins_eint_default;
	struct pinctrl_state *pins_eint_pulldown;
	struct pinctrl_state *spiio_gpio_mode;
	struct pinctrl_state *spiio_spi_mode;
	struct regulator *vreg_3v3;
	struct regulator *vreg_1v8;
	struct notifier_block disp_notifier;
	struct mutex lock;
	int irq_gpio;
	int pwr_gpio;
	int irq_num;
	bool irq_enabled;
	bool power_enabled;
	u32 rst_low_time;
	u32 rst_high_time;
	u32 netlink_num;
	u32 nl_pid;
	int fingerdown;
};

static struct fp_device *g_fp;

/* Weak stubs if mi_disp / spi-mt65xx are not linked in standalone build */
extern void spi_enable_fingerprint_clk(void) __weak;
extern void spi_disable_fingerprint_clk(void) __weak;

static void fp_netlink_send(struct fp_device *fp, u8 msg)
{
	struct sk_buff *skb;
	struct nlmsghdr *nlh;
	int len = NLMSG_SPACE(1);

	if (!fp || !fp->nl_sk || !fp->nl_pid)
		return;

	skb = alloc_skb(len, GFP_ATOMIC);
	if (!skb)
		return;

	nlh = nlmsg_put(skb, 0, 0, 0, 1, 0);
	if (!nlh) {
		kfree_skb(skb);
		return;
	}
	*(u8 *)nlmsg_data(nlh) = msg;
	NETLINK_CB(skb).dst_group = 0;
	netlink_unicast(fp->nl_sk, skb, fp->nl_pid, MSG_DONTWAIT);
}

static void fp_netlink_recv(struct sk_buff *skb)
{
	struct nlmsghdr *nlh;

	if (!skb || !g_fp)
		return;
	if (skb->len >= nlmsg_total_size(0)) {
		nlh = nlmsg_hdr(skb);
		g_fp->nl_pid = nlh->nlmsg_pid;
	}
}

static int fp_netlink_init(struct fp_device *fp)
{
	struct netlink_kernel_cfg cfg = {
		.input = fp_netlink_recv,
	};

	if (!fp->netlink_num)
		return -EINVAL;

	fp->nl_sk = netlink_kernel_create(&init_net, fp->netlink_num, &cfg);
	if (!fp->nl_sk) {
		pr_err("xiaomi-fp: netlink create failed (%u)\n", fp->netlink_num);
		return -ENOMEM;
	}
	return 0;
}

static void fp_netlink_destroy(struct fp_device *fp)
{
	if (fp->nl_sk) {
		netlink_kernel_release(fp->nl_sk);
		fp->nl_sk = NULL;
	}
}

static void fp_enable_irq(struct fp_device *fp)
{
	if (fp->irq_num > 0 && !fp->irq_enabled) {
		enable_irq(fp->irq_num);
		fp->irq_enabled = true;
	}
}

static void fp_disable_irq(struct fp_device *fp)
{
	if (fp->irq_num > 0 && fp->irq_enabled) {
		disable_irq_nosync(fp->irq_num);
		fp->irq_enabled = false;
	}
}

static irqreturn_t fp_irq_handler(int irq, void *dev_id)
{
	struct fp_device *fp = dev_id;

	fp_netlink_send(fp, FP_NETLINK_IRQ);
	return IRQ_HANDLED;
}

static int fp_power_on(struct fp_device *fp)
{
	int ret = 0;

	if (fp->power_enabled)
		return 0;
	if (fp->vreg_3v3)
		ret = regulator_enable(fp->vreg_3v3);
	if (!ret && fp->vreg_1v8)
		ret = regulator_enable(fp->vreg_1v8);
	if (!ret)
		fp->power_enabled = true;
	return ret;
}

static int fp_power_off(struct fp_device *fp)
{
	if (!fp->power_enabled)
		return 0;
	if (fp->vreg_1v8)
		regulator_disable(fp->vreg_1v8);
	if (fp->vreg_3v3)
		regulator_disable(fp->vreg_3v3);
	fp->power_enabled = false;
	return 0;
}

static void fp_hw_reset_delay(struct fp_device *fp, u32 low_ms, u32 high_ms)
{
	if (low_ms)
		mdelay(low_ms);
	if (high_ms)
		mdelay(high_ms);
}

static ssize_t fingerdown_show(struct device *dev,
			       struct device_attribute *attr, char *buf)
{
	return sysfs_emit(buf, "%d\n", g_fp ? g_fp->fingerdown : 0);
}

static ssize_t fingerdown_store(struct device *dev,
				struct device_attribute *attr,
				const char *buf, size_t count)
{
	int val;

	if (!g_fp || kstrtoint(buf, 10, &val))
		return -EINVAL;
	g_fp->fingerdown = val;
	return count;
}
static DEVICE_ATTR_RW(fingerdown);

static struct attribute *fp_attrs[] = {
	&dev_attr_fingerdown.attr,
	NULL,
};

static const struct attribute_group fp_attr_group = {
	.attrs = fp_attrs,
};

static long fp_ioctl(struct file *filp, unsigned int cmd, unsigned long arg)
{
	struct fp_device *fp = g_fp;
	struct fp_key key;
	struct fp_rst_time rt;
	u8 nl_val;

	if (!fp || _IOC_TYPE(cmd) != FP_IOC_MAGIC)
		return -ENOTTY;

	switch (cmd) {
	case FP_IOC_INIT:
		nl_val = (u8)fp->netlink_num;
		if (copy_to_user((void __user *)arg, &nl_val, sizeof(nl_val)))
			return -EFAULT;
		break;
	case FP_IOC_EXIT:
		fp_disable_irq(fp);
		break;
	case FP_IOC_RESET:
		fp_hw_reset_delay(fp, fp->rst_low_time ?: 3, fp->rst_high_time ?: 10);
		break;
	case FP_IOC_RESET_TIME_MS:
		if (copy_from_user(&rt, (void __user *)arg, sizeof(rt)))
			return -EFAULT;
		if (!rt.low_time || !rt.high_time)
			return -EINVAL;
		fp_hw_reset_delay(fp, rt.low_time, rt.high_time);
		break;
	case FP_IOC_ENABLE_IRQ:
		fp_enable_irq(fp);
		break;
	case FP_IOC_DISABLE_IRQ:
		fp_disable_irq(fp);
		break;
	case FP_IOC_ENABLE_SPI_CLK:
		if (spi_enable_fingerprint_clk)
			spi_enable_fingerprint_clk();
		break;
	case FP_IOC_DISABLE_SPI_CLK:
		if (spi_disable_fingerprint_clk)
			spi_disable_fingerprint_clk();
		break;
	case FP_IOC_ENABLE_POWER:
		return fp_power_on(fp);
	case FP_IOC_DISABLE_POWER:
		return fp_power_off(fp);
	case FP_IOC_INPUT_KEY_EVENT:
		if (copy_from_user(&key, (void __user *)arg, sizeof(key)))
			return -EFAULT;
		if (fp->input) {
			input_report_key(fp->input, key.key, key.value);
			input_sync(fp->input);
		}
		break;
	case FP_IOC_REQUEST_RESOURCE:
	case FP_IOC_RELEASE_RESOURCE:
	case FP_IOC_ENTER_SLEEP_MODE:
	case FP_IOC_GET_FW_INFO:
	case FP_IOC_CHIP_INFO:
	case FP_IOC_DEV_INFO:
	case FP_IOC_RESET_OUT_LOW:
	case FP_IOC_REMOVE:
		break;
	default:
		return -EINVAL;
	}
	return 0;
}

static int fp_open(struct inode *inode, struct file *filp)
{
	filp->private_data = g_fp;
	return 0;
}

static int fp_release(struct inode *inode, struct file *filp)
{
	return 0;
}

static const struct file_operations fp_fops = {
	.owner		= THIS_MODULE,
	.open		= fp_open,
	.release	= fp_release,
	.unlocked_ioctl	= fp_ioctl,
	.compat_ioctl	= fp_ioctl,
	.llseek		= noop_llseek,
};

static int fp_create_input_device(struct fp_device *fp)
{
	int ret;

	fp->input = input_allocate_device();
	if (!fp->input)
		return -ENOMEM;

	fp->input->name = FP_DEV_NAME;
	fp->input->id.vendor = 0x0666;
	fp->input->id.product = 0x0888;
	input_set_capability(fp->input, EV_KEY, KEY_HOME);
	input_set_capability(fp->input, EV_KEY, KEY_MENU);
	input_set_capability(fp->input, EV_KEY, KEY_BACK);
	input_set_capability(fp->input, EV_KEY, KEY_POWER);
	input_set_capability(fp->input, EV_KEY, 306);

	ret = input_register_device(fp->input);
	if (ret) {
		input_free_device(fp->input);
		fp->input = NULL;
	}
	return ret;
}

static int fp_probe(struct platform_device *pdev)
{
	struct fp_device *fp;
	struct device_node *np = pdev->dev.of_node;
	int ret;

	fp = devm_kzalloc(&pdev->dev, sizeof(*fp), GFP_KERNEL);
	if (!fp)
		return -ENOMEM;

	fp->pdev = pdev;
	mutex_init(&fp->lock);
	g_fp = fp;

	of_property_read_u32(np, "netlink-event", &fp->netlink_num);
	of_property_read_u32(np, "xiaomi,rst_low_time", &fp->rst_low_time);
	of_property_read_u32(np, "xiaomi,rst_high_time", &fp->rst_high_time);

	fp->vreg_3v3 = devm_regulator_get_optional(&pdev->dev, "fp_3v3_vreg");
	if (IS_ERR(fp->vreg_3v3))
		fp->vreg_3v3 = NULL;
	fp->vreg_1v8 = devm_regulator_get_optional(&pdev->dev, "fp_1v8_vreg");
	if (IS_ERR(fp->vreg_1v8))
		fp->vreg_1v8 = NULL;

	fp->pinctrl = devm_pinctrl_get(&pdev->dev);
	if (!IS_ERR(fp->pinctrl)) {
		fp->pins_eint_default = pinctrl_lookup_state(fp->pinctrl, "pins_eint_default");
		fp->pins_eint_pulldown = pinctrl_lookup_state(fp->pinctrl, "pins_eint_pulldown");
		fp->spiio_gpio_mode = pinctrl_lookup_state(fp->pinctrl, "spiio_gpio_mode");
		fp->spiio_spi_mode = pinctrl_lookup_state(fp->pinctrl, "spiio_spi_mode");
	}

	ret = alloc_chrdev_region(&fp->devt, 0, 1, FP_DEV_NAME);
	if (ret)
		return ret;

	cdev_init(&fp->cdev, &fp_fops);
	fp->cdev.owner = THIS_MODULE;
	ret = cdev_add(&fp->cdev, fp->devt, 1);
	if (ret)
		goto err_chrdev;

	fp->class = class_create(FP_CLASS_NAME);
	if (IS_ERR(fp->class)) {
		ret = PTR_ERR(fp->class);
		goto err_cdev;
	}

	fp->device = device_create(fp->class, NULL, fp->devt, fp, FP_DEV_NAME);
	if (IS_ERR(fp->device)) {
		ret = PTR_ERR(fp->device);
		goto err_class;
	}

	if (sysfs_create_group(&pdev->dev.kobj, &fp_attr_group))
		dev_warn(&pdev->dev, "failed to create fingerdown sysfs group\n");
	fp_create_input_device(fp);
	fp_netlink_init(fp);

	fp->irq_num = platform_get_irq_optional(pdev, 0);
	if (fp->irq_num > 0) {
		ret = devm_request_threaded_irq(&pdev->dev, fp->irq_num, NULL,
						fp_irq_handler,
						IRQF_TRIGGER_RISING | IRQF_ONESHOT,
						"xiaomi_fp_irq", fp);
		if (!ret) {
			fp->irq_enabled = true;
			fp_disable_irq(fp);
		}
	}

	dev_info(&pdev->dev, "xiaomi_spi_tee (6.12 RE) probed successfully\n");
	return 0;

err_class:
	class_destroy(fp->class);
err_cdev:
	cdev_del(&fp->cdev);
err_chrdev:
	unregister_chrdev_region(fp->devt, 1);
	return ret;
}

static void fp_remove(struct platform_device *pdev)
{
	struct fp_device *fp = g_fp;

	if (!fp)
		return;
	fp_netlink_destroy(fp);
	if (fp->input)
		input_unregister_device(fp->input);
	sysfs_remove_group(&pdev->dev.kobj, &fp_attr_group);
	device_destroy(fp->class, fp->devt);
	class_destroy(fp->class);
	cdev_del(&fp->cdev);
	unregister_chrdev_region(fp->devt, 1);
	g_fp = NULL;
}

static const struct of_device_id fp_of_match[] = {
	{ .compatible = "xiaomi,xiaomi-fp" },
	{},
};
MODULE_DEVICE_TABLE(of, fp_of_match);

static struct platform_driver fp_platform_driver = {
	.driver = {
		.name = FP_DEV_NAME,
		.of_match_table = fp_of_match,
	},
	.probe = fp_probe,
	.remove = fp_remove,
};

module_platform_driver(fp_platform_driver);

MODULE_AUTHOR("xiaomi");
MODULE_DESCRIPTION("Xiaomi Fingerprint driver (6.12 RE)");
MODULE_LICENSE("GPL");
MODULE_ALIAS("xiaomi-fp");
