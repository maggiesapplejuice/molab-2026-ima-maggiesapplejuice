"""Automatic routing on a tiny made-up network: L to Union Sq, transfer to the 4/5/6, up to 59 St."""
from leavenow.routing import plan_itineraries
from leavenow.static_gtfs import Pattern, Station, StationIndex

IDX = StationIndex(
    stations={
        "L06": Station("L06", "1 Av", 40.7309, -73.9816, ["L"]),
        "L03": Station("L03", "14 St-Union Sq", 40.7348, -73.9907, ["L"]),
        "635": Station("635", "14 St-Union Sq", 40.7347, -73.9900, ["4", "5", "6"]),
        "631": Station("631", "Grand Central-42 St", 40.7518, -73.9768, ["4", "5", "6"]),
        "629": Station("629", "59 St", 40.7625, -73.9680, ["4", "5", "6"]),
    },
    transfers={"L03": {"635": 180}, "635": {"L03": 180}},
    patterns=[
        Pattern("L", ["L06N", "L03N"], [0, 180], 100),
        Pattern("6", ["635N", "631N", "629N"], [0, 420, 660], 100),
        Pattern("4", ["635N", "631N", "629N"], [0, 300, 480], 100),
    ],
)


def test_finds_l_then_456_transfer():
    home, work = (40.7300, -73.9813), (40.7612, -73.9676)
    its = plan_itineraries(IDX, *home, *work, walk_speed_m_s=1.9)
    transit = [it for it in its if not it.walk_only]
    legs = [[(l["origin_stop_id"], l["dest_stop_id"], tuple(l["route_ids"])) for l in it.legs] for it in transit]
    assert [("L06N", "L03N", ("L",)), ("635N", "629N", ("4", "6"))] in legs
    two = next(it for it in transit if len(it.legs) == 2)
    assert two.legs[1]["transfer_walk_s"] == 180


def test_short_trip_is_walk():
    its = plan_itineraries(IDX, 40.7300, -73.9813, 40.7309, -73.9830, walk_speed_m_s=1.4)
    assert its[0].walk_only
