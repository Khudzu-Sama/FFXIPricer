import csv
import json
import re
import time
import urllib.parse
import urllib.request

# 1/19/2026 - 37,000,000
# 1/22/2026 - 70,000,000

SERVER = "Odin"
# use //findAll :yourcharactername --export="khudzu-pricer" to export inventory
INVENTORY_FILE = "khudzu-pricer.csv"
# Stacked items don't work at the moment, just remove them and add manually for now
STACKED_ITEMS = {
    "Heroism Crystal": "heroism-crystal",
    "Heroism Aggregate": "heroism-aggregate"
}

def parse_inventory(filepath: str) -> dict[str, int]:
    """Parse a semicolon-separated inventory file and return a dict of item_name -> count."""
    inventory = {}

    with open(filepath, 'r', encoding='utf-8') as f:
        reader = csv.reader(f, delimiter=';')
        next(reader)  # Skip header row

        for row in reader:
            if len(row) >= 4 and row[1] == "inventory":
                item_name = row[2]
                count = int(row[3])
                inventory[item_name] = count

    return inventory


def fetch_page(url: str) -> str | None:
    """Fetch a page and return its HTML content."""
    try:
        req = urllib.request.Request(url, headers={
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36'
        })
        with urllib.request.urlopen(req, timeout=30) as response:
            return response.read().decode('utf-8')
    except Exception as e:
        print(f"  Error fetching {url}: {e}")
        return None


def extract_median_for_server(html: str, server: str) -> int | None:
    """Extract the median price for a specific server from the HTML."""
    match = re.search(r'Item\.server_medians\s*=\s*(\[.*?\]);', html)
    if match:
        server_medians = json.loads(match.group(1))
        for entry in server_medians:
            if entry.get("server_name") == server:
                return entry.get("median")
    return None


def get_median_price(item_name: str, server: str = SERVER) -> int | None:
    """Fetch the median price for an item from FFXIAH for a specific server."""
    encoded_name = urllib.parse.quote(item_name)
    search_url = f"https://www.ffxiah.com/search/item?q={encoded_name}"

    print(f"  URL: {search_url}")

    html = fetch_page(search_url)
    if not html:
        return None

    # If this is a stacked item, get the item ID and fetch the stack page
    if item_name in STACKED_ITEMS:
        id_match = re.search(r'Item\.id\s*=\s*(\d+)', html)
        if id_match:
            item_id = id_match.group(1)
            url_name = STACKED_ITEMS[item_name]
            stack_url = f"https://www.ffxiah.com/item/{item_id}/{url_name}/?stack=1"
            print(f"  Stack URL: {stack_url}")
            time.sleep(0.5)
            html = fetch_page(stack_url)
            if not html:
                return None

    return extract_median_for_server(html, server)


def main():
    inventory = parse_inventory(INVENTORY_FILE)

    results = []
    total_value = 0

    print("Fetching prices from FFXIAH...\n")

    for item_name, count in inventory.items():
        # For stacked items, 99 items = 1 stack, ignore remainder
        if item_name in STACKED_ITEMS:
            count = count // 99

        print(f"Looking up: {item_name}...")
        median_price = get_median_price(item_name)

        if median_price is not None:
            item_total = median_price * count
            total_value += item_total
            results.append((item_name, count, median_price, item_total))
            print(f"  Median: {median_price:,} gil")
        else:
            results.append((item_name, count, None, 0))
            print(f"  Price not found")

        # Be polite to the server
        time.sleep(0.5)

    # Print summary
    print("\n" + "=" * 80)
    print(f"{'Item':<30} {'Count':>8} {'Median':>12} {'Total':>15}")
    print("=" * 80)

    for item_name, count, median, item_total in results:
        median_str = f"{median:,}" if median else "N/A"
        total_str = f"{item_total:,}" if median else "N/A"
        print(f"{item_name:<30} {count:>8} {median_str:>12} {total_str:>15}")

    print("=" * 80)
    print(f"{'TOTAL VALUE':<30} {'':<8} {'':<12} {total_value:>15,}")
    print("=" * 80)


if __name__ == "__main__":
    main()
