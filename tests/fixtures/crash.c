#include <stdio.h>
#include <string.h>

struct node {
    int value;
    struct node *next;
};

static int sum(struct node *head) {
    int total = 0;
    while (1) {
        total += head->value;
        head = head->next;
    }
    return total;
}

int main(void) {
    struct node c = {3, NULL};
    struct node b = {2, &c};
    struct node a = {1, &b};
    printf("sum: %d\n", sum(&a));
    return 0;
}
