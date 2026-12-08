# Invoice two orders. Expected output:
#   order A: 2 lines, total 31.50
#   order B: 1 line, total 8.00
# The program prints something else for order B.


def add_line(sku, qty, price, lines=[]):
    lines.append({"sku": sku, "qty": qty, "price": price})
    return lines


def invoice(name, lines):
    total = sum(line["qty"] * line["price"] for line in lines)
    noun = "line" if len(lines) == 1 else "lines"
    print(f"order {name}: {len(lines)} {noun}, total {total:.2f}")
    return total


def main():
    a = add_line("pen", 3, 2.50)
    a = add_line("notebook", 4, 6.00, a)
    invoice("A", a)

    b = add_line("eraser", 8, 1.00)
    invoice("B", b)


if __name__ == "__main__":
    main()
