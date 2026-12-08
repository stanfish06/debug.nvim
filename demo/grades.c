// Letter grades from scores. A score at a threshold earns that grade. Expected output:
//   48 -> F
//   50 -> D
//   69 -> D
//   70 -> C
//   91 -> A
// Some grades come out wrong.
// Build: gcc -g -O0 -o demo/build/grades demo/grades.c
#include <stdio.h>

static const int thresholds[] = {50, 70, 85, 90};
static const char letters[] = "FDCBA";

// Binary search for the number of thresholds the score has reached.
static int reached(int score) {
    int lo = 0, hi = sizeof(thresholds) / sizeof(thresholds[0]);
    while (lo < hi) {
        int mid = (lo + hi) / 2;
        if (score > thresholds[mid]) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

int main(void) {
    int scores[] = {48, 50, 69, 70, 91};
    for (int i = 0; i < 5; i++) {
        printf("%d -> %c\n", scores[i], letters[reached(scores[i])]);
    }
    return 0;
}
