from leavenow.engine import LegSpec, RouteSpec, best_of_routes, plan_trip, risk_walk, walk_plan
from leavenow.feeds import Snapshot, Train

T0 = 1_800_000_000  # an arbitrary "1:00 pm"


def m(minutes: float) -> int:
    return T0 + int(minutes * 60)


# Maggie's commute: L 1 Av -> Union Sq, 3:00 transfer, 4/5/6 Union Sq -> 59 St,
# 3:30 walk + 1:30 inside, 4:45 walk to the L + 0:45 entry.
COMMUTE = RouteSpec(
    legs=[
        LegSpec("L06N", "L03N", ["L"]),
        LegSpec("635N", "629N", ["4", "5", "6"], transfer_walk_s=180),
    ],
    access_walk_s=285,
    entry_buffer_s=45,
    egress_walk_s=210,
    inside_time_s=90,
)


def worked_example_snapshot() -> Snapshot:
    # Times from the PRD's worked example, in minutes after 1:00.
    return Snapshot.from_trains(
        [
            Train("L1", "L", {"L06N": m(35), "L03N": m(37)}),
            Train("L2", "L", {"L06N": m(40), "L03N": m(42)}),
            Train("L3", "L", {"L06N": m(44), "L03N": m(46)}),
            Train("4a", "4", {"635N": m(40.5), "629N": m(48)}),
            Train("5a", "5", {"635N": m(45.5), "629N": m(53)}),
            Train("6a", "6", {"635N": m(49), "629N": m(62)}),
            Train("4b", "4", {"635N": m(51.5), "629N": m(59)}),
            # An express that skips 59 St must be ignored.
            Train("5skip", "5", {"635N": m(46), "631N": m(50)}),
        ]
    )


def test_worked_example_picks_latest_feasible_chain():
    arrive_by = m(59)  # 1:59
    plan = plan_trip(worked_example_snapshot(), COMMUTE, arrive_by, now=m(20))
    assert plan is not None and plan.feasible
    assert [leg.trip_id for leg in plan.legs] == ["L2", "5a"]
    assert plan.leave_at == m(40) - 285 - 45  # 1:34:30
    assert plan.arrive_at == m(53) + 210 + 90  # 1:58 at the desk


def test_infeasible_returns_least_late_option():
    plan = plan_trip(worked_example_snapshot(), COMMUTE, arrive_by=m(50), now=m(20))
    assert plan is not None and not plan.feasible
    assert plan.legs[0].trip_id == "L1"


def test_trains_you_can_no_longer_reach_are_skipped():
    # At 1:35 you can't make the 1:40 L any more (5:30 needed), so the 1:44 is the only one.
    plan = plan_trip(worked_example_snapshot(), COMMUTE, arrive_by=m(59), now=m(35))
    assert plan is not None
    assert plan.legs[0].trip_id == "L3"
    assert not plan.feasible


def test_next_train_skips_the_targeted_one():
    plan = plan_trip(worked_example_snapshot(), COMMUTE, m(59), now=m(20), skip_trip_ids=["L2"])
    assert plan.legs[0].trip_id == "L1"


def test_express_that_leaves_later_but_arrives_first_wins():
    snap = Snapshot.from_trains(
        [
            Train("L", "L", {"L06N": m(10), "L03N": m(12)}),
            Train("6", "6", {"635N": m(15), "629N": m(28)}),
            Train("4", "4", {"635N": m(16), "629N": m(23)}),
        ]
    )
    plan = plan_trip(snap, COMMUTE, arrive_by=m(40), now=m(0))
    assert plan.legs[1].trip_id == "4"


def test_route_showdown_picks_later_departure():
    early = plan_trip(worked_example_snapshot(), COMMUTE, m(59), now=m(20))
    late = walk_plan(m(59), walk_s=600)
    late.feasible = True
    assert best_of_routes([early, late]) is late


def test_risk_walk_levels():
    assert risk_walk("safe", 270, 300) == 300
    assert risk_walk("tight", 270, 300) == 270
    assert risk_walk("normal", 270, 300) == 285
    samples = [260, 270, 275, 280, 290, 300, 310]
    assert risk_walk("normal", 270, 300, samples) == 280
    assert risk_walk("safe", 270, 300, samples) > risk_walk("tight", 270, 300, samples)


def test_miss_cost_flags_a_long_gap_and_lateness():
    from leavenow.engine import LegPlan, Plan
    from leavenow.planner import miss_cost

    p = Plan(leave_at=1000, arrive_at=3000, legs=[LegPlan("t1", "L", "L06N", "L03N", 1300, 1500)])
    p.next_depart, p.backup_arrive_at = 1300 + 18 * 60, 3000 + 18 * 60
    assert miss_cost(p, arrive_by=3060) == "don't miss it. next L is 18 min later, you'd be 17 min late."
    p.next_depart, p.backup_arrive_at = 1300 + 4 * 60, 3000 + 4 * 60
    assert miss_cost(p, arrive_by=3600) is None  # trains every 4 min, still on time: no drama
    p.next_depart, p.backup_arrive_at = 1300 + 12 * 60, 3000 + 12 * 60
    assert miss_cost(p, arrive_by=4000) == "don't miss it. next L is 12 min later."
