#include <dlfcn.h>
#include <stdio.h>

typedef int (*gpio_get_fn)(const char *pin_name, unsigned char *value);
typedef int (*gpio_list_fn)(void *records, unsigned char *count);

static void read_pin(gpio_get_fn get_output, gpio_get_fn get_input, const char *pin_name) {
    unsigned char output = 0xff;
    unsigned char input = 0xff;
    int out_ret = get_output ? get_output(pin_name, &output) : -999;
    int in_ret = get_input ? get_input(pin_name, &input) : -999;

    printf("%s output_ret=%d output=%u input_ret=%d input=%u\n",
           pin_name, out_ret, output, in_ret, input);
}

int main(int argc, char **argv) {
    const char *default_pins[] = {
        "PIN_U2_SW_EN2",
        "PIN_U2_SW_SEL2",
        "PIN_U2_SW_EN",
        "PIN_U2_SW_SEL",
        "PIN_SWITCH_USB_HUB",
        "PIN_USB3_0_SWITCH_1",
        "PIN_USB3_0_SWITCH_2",
        NULL,
    };

    void *handle = dlopen("librtk_hal_gpio.so", RTLD_NOW);
    if (!handle) {
        fprintf(stderr, "dlopen librtk_hal_gpio.so failed: %s\n", dlerror());
        return 1;
    }

    gpio_get_fn get_output = (gpio_get_fn)dlsym(handle, "RHAL_GPIO_GetPortOutput");
    gpio_get_fn get_input = (gpio_get_fn)dlsym(handle, "RHAL_GPIO_GetPortInput");
    gpio_list_fn get_list = (gpio_list_fn)dlsym(handle, "RHAL_GPIO_GetGPIOList");
    if (!get_output || !get_input) {
        fprintf(stderr, "dlsym failed: get_output=%p get_input=%p err=%s\n",
                (void *)get_output, (void *)get_input, dlerror());
        return 2;
    }

    if (argc > 1 && argv[1][0] == '-' && argv[1][1] == '-' && argv[1][2] == 'l') {
        unsigned char records[0x4c * 256] = {0};
        unsigned char count = 0;
        int ret = get_list ? get_list(records, &count) : -999;
        printf("gpio_list_ret=%d count=%u\n", ret, count);
        if (ret == 0) {
            for (unsigned int i = 0; i < count && i < 256; ++i) {
                unsigned char *rec = records + i * 0x4c;
                printf("[%03u] meta=%02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x name=%s\n",
                       i,
                       rec[0], rec[1], rec[2], rec[3], rec[4], rec[5],
                       rec[6], rec[7], rec[8], rec[9], rec[10], rec[11],
                       (char *)(rec + 12));
            }
        }
        dlclose(handle);
        return ret == 0 ? 0 : 3;
    }

    if (argc > 1) {
        for (int i = 1; i < argc; ++i) {
            read_pin(get_output, get_input, argv[i]);
        }
    } else {
        for (int i = 0; default_pins[i]; ++i) {
            read_pin(get_output, get_input, default_pins[i]);
        }
    }

    dlclose(handle);
    return 0;
}
