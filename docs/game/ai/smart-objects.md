# Smart objects, fences and place queries

A fixed step binds `behavior.Smart_Offers` and combines it with a reference to `Claims` in
`Smart_View{offers=offers, claims=core.ref(claims)}`. Minds use `behavior.mind_smart_view`.
Bind `^behavior.Smart_Uses` to spend an offer.

## An object that offers a use

```odin
USE_AMMO :: behavior.Smart_Use(1) // the game's ids; 0 is none
ours := behavior.Teams(1 << u32(TEAM_ENEMY))
core.commands_add(c, crate, behavior.Smart_Object{offers = {
    0 = {use=USE_AMMO, at={0,0,1.1}, users=1, uses=4, cooldown=8, teams=ours},
}})
```

`at` is where the user stands, in the object's frame; `yaw` is which way it faces there, from the
object's front; `enter` is where it comes to `at` from, relative to `at` (zero: straight to it);
`uses` 0 is unlimited; `teams` none is open to anyone. `Smart_Object` is also a component to add
to an entity in a scene. Give each independently reservable position its own offer.

## Going to use it

In the [mind step](mind.md), use an `Agent_World` parameter group with
`world:behavior.Mind_World` first. Add `uses:^behavior.Smart_Uses` for consumable offers and
`places:behavior.Place_World` for cover queries.

`think` proposes a trip to an open offer. `offer_act` claims it, follows the object through
`enter` and `at`, faces `yaw` and waits. It fails if the offer disappears or closes before use.
Higher `Smart_User.priority` can take a claim from a walking user until that user faces the
object or calls `ai.claim_use`:

```odin
user := behavior.Smart_User{entity=behavior.agent(t), team=TEAM_ENEMY}
if _, open := behavior.smart_nearest(behavior.mind_smart_view(t), USE_AMMO, here, 60, user); open {
    ai.propose(t, .Get_Ammo, 0.85)
}

get_ammo :: proc(a:^ai.Act(Act)) -> ai.Status {
    uses := (^Agent_World)(a.user).uses
    user := behavior.Smart_User{entity=behavior.agent(a), team=TEAM_ENEMY}
    status, found := behavior.offer_act(a, USE_AMMO, user, 60, 1) // radius, wait s
    if a.phase == .Enter {ai.commit(a, 0.8)} // a trip is not left half done
    if a.phase == .Exit || status != .Success {return status}
    // ...refill the agent's own component here...
    behavior.smart_used(uses, found) // counts the use and starts the cooldown
    return .Success
}
```

## A fence or door the game crosses

A `nav.Nav_Link` whose kind the game declares (`LINK_VAULT :: nav.Nav_Link_Kind(7)`; the agent
lists it in `Nav_Agent.manual`) plus a `Smart_Object` offer on the same entity. When the agent
reaches it, its `Nav_Path` is `Crossing` with `manual` and names the link entity. Only the link's
`capacity` says how many cross at once (one: exclusive); the offer's `users` does not count.
`cross_act` waits while the offer is closed to the agent (spent, cooling down), takes the time it
says and calls `nav.nav_crossing_skip`, which puts the agent at the end of the link, or leaves it
where a clip warped onto `nav.nav_crossing_target` (`anim.motion_target`) took it. A `passthrough`
link lets it through its geometry while rays still hit it (bullets hit a zombie on a barricade);
moved by a pose target, call `nav.nav_crossing_done` once it reaches the other end.

```odin
if p, ok := behavior.agent_path(t); ok && p.state == .Crossing && p.manual && p.kind == LINK_VAULT {
    ai.propose(t, .Vault, 1)
}
vault :: proc(a:^ai.Act(Act)) -> ai.Status {
    if ai.entering(a) {ai.commit(a, 1)}
    user := behavior.Smart_User{entity=behavior.agent(a), team=TEAM_ENEMY}
    return behavior.cross_act(a, USE_VAULT, user, 0.6)
}
```

## Choosing a place (cover, flank)

`place_pick` returns `Waiting` while the navmesh builds or the tick has spent its budget. Retry.
A fixed step submits `place_query` through `^behavior.Place_Requests` and reads the answer from
`^core.Table(behavior.Place_Result,.Read)`. Try layouts and tests with `behavior.query`.
`Remembered` uses last known positions of enemies of the chosen teams and anonymous noises.
`arc` limits `Rings` to a span in radians around the center's facing direction.
Order tests freely. Rays and path searches run only where they can change the answer.
Set `Place_Test.sight_layers` to choose the blockers for a visibility test. For influence or
cover scores, set `Behavior_Settings.influence_enabled` in project settings. Place
`influence_center` between the groups you want to sample. The grid spans
`influence_size * influence_cell` meters on each side. It also serves queries without NPCs.
Cover needs room for nine rays per cell. Disabling the map clears both influence and cover.

```odin
cover :: proc(a:^ai.Act(Act)) -> ai.Status {
    places := (^Agent_World)(a.user).places
    if ai.stage(a) == 0 {
        q := behavior.Place_Query{center=.Querier, layout=.Offers, use=USE_COVER, outer=14, keep=1}
        falling := ai.Response{kind=.Linear, slope=-1, shift_y=1}
        q.tests[0] = {measure=.Visible, from=.Target, target=enemy, min=0, max=1, response=falling}
        q.tests[1] = {measure=.Path, from=.Querier, min=0, max=30, response=falling}
        q.test_count = 2
        r := behavior.place_pick(a, places, q) // the querier is the agent
        if r.status == .Waiting {return .Running}
        if r.status != .Found {return .Failure}
        // r.points[0] is the best place; r.entities[0] and r.offers[0] name its object and offer
    }
}
```

Set the query's `priority` to the querier's `Smart_User.priority`. With the answer, use
`smart_offer_at` with the returned entity and offer index to check whether it can still be taken.
Claim it with `smart_claim` and walk to the result point. Check `ai.claim_held(a)` while walking
and call `ai.claim_use(a)` when the agent starts using it.

## Perception and reservations from a step

Add `behavior.Perceiver` to an observer and `behavior.Perceivable` to subjects it can see.
Set `Perceiver.sight_layers` for the collision layers that should block sight. Read observations
through `behavior.perceived` or `behavior.perception_best`. Observations carry the senses that
detected the subject and a confidence that decays as the observation ages.

A fixed server step can bind `^behavior.Claims` and take a slot with `claim_take`.
Use `attack_token(target)` for an attack slot or `smart_key(found)` for an offer. Check with
`claim_open` or `claim_held`. Renew each tick while the holder needs its slot and release it with
`claim_release` when it is done. Call `claim_use` to protect a holder once it starts using a slot.
