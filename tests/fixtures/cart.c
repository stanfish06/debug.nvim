#include <stdio.h>

struct item {
    const char *name;
    int price;
    int qty;
};

static int line_total(const struct item *it) {
    int total = it->price * it->qty;
    return total;
}

static int cart_total(const struct item *items, int n) {
    int total = 0;
    for (int i = 0; i < n; i++) {
        total += line_total(&items[i]);
    }
    return total;
}

int main(void) {
    struct item items[] = {
        {"pen", 3, 2},
        {"book", 12, 1},
        {"bag", 25, 1},
    };
    int n = sizeof(items) / sizeof(items[0]);
    printf("items: %d\n", n);
    int total = cart_total(items, n);
    printf("total: %d\n", total);
    return 0;
}
