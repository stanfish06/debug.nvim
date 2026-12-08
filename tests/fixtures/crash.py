def ratio(done, total):
    return done / total


def main():
    jobs = [(3, 4), (1, 2), (0, 0)]
    for done, total in jobs:
        print(f"{done}/{total} = {ratio(done, total):.2f}")


main()
