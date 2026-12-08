def line_total(item):
    price = item["price"]
    qty = item["qty"]
    return price * qty


def cart_total(items, discount):
    total = 0
    for i, item in enumerate(items):
        total += line_total(item)
    if discount:
        total = total - total * discount
    return total


def main():
    items = [
        {"name": "pen", "price": 3, "qty": 2},
        {"name": "book", "price": 12, "qty": 1},
        {"name": "bag", "price": 25, "qty": 1},
    ]
    print("items:", len(items))
    total = cart_total(items, 0.1)
    print(f"total: {total:.2f}")


if __name__ == "__main__":
    main()
