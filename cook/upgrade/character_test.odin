package upgrade

import "core:testing"
import "mirai:asset"
import "mirai:std/base"
import mm "mirai:std/math"

@(test)
character_12_upgrades_path_settings_and_deduplicates_shared_spheres :: proc(t:^testing.T) {
    kind:=asset.Fourcc(0x52414843)
    id:=base.Asset_Id{918,281}
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    doc:asset.Document
    asset.document_init(&doc,kind,id)
    defer asset.document_destroy(&doc)
    doc.kind_version=12
    old:=[2]Character_Spring_12{}
    for &row,i in old {
        base.text_set(row.name[:],"first" if i==0 else "second")
        base.text_set(row.root.path[:],"scalp")
        base.text_set(row.end.path[:],"tip_a" if i==0 else "tip_b")
        row.enabled,row.weight=true,.7
        row.settings.gravity,row.settings.force={0,-4,0},{0,0,2}
        row.settings.stiffness,row.settings.damping,row.settings.radius=55,3,.02
        row.settings.max_step,row.settings.reset_distance=1.0/90,3
        row.collisions[0].position,row.collisions[0].radius={.1,.2,.3},.15
        row.collision_count=1
    }
    _,error:=asset.document_put(&doc,&types,"springs",old[:])
    if !testing.expect_value(t,error,asset.Error.None) {return}
    original,encode:=asset.document_bytes(&doc)
    defer delete(original)
    if !testing.expect_value(t,encode,asset.Error.None) {return}
    c:=Context{types=&types}
    migrated,changed,upgrade_error:=bytes(original,&c,steps())
    defer delete(migrated)
    if !testing.expect(t,changed && upgrade_error==.None) {return}
    file:asset.Asset
    if !testing.expect_value(t,asset.asset_open(&file,migrated),asset.Error.None) {return}
    defer asset.asset_close(&file)
    testing.expect_value(t,file.blob.header.kind_version,u16(13))
    testing.expect_value(t,file.blob.header.id,id)
    _,found:=asset.asset_table(&file,"springs")
    testing.expect(t,!found)
    rows,row_error:=asset.asset_rows(&file,&types,"bone_dynamics","",Character_Dynamics_13)
    if !testing.expect(t,row_error==.None && len(rows)==2) {return}
    testing.expect(t,rows[0].roots==1 && rows[0].tips==1 && rows[0].excluded==0)
    settings:=rows[0].definition.settings
    testing.expect(t,rows[0].definition.enabled && rows[0].definition.weight==.7 &&
        settings.root==settings.tip && settings.root.stiffness==55 && settings.root.damping==3 &&
        settings.root.radius==.02 && settings.force=={0,0,2} && settings.teleport_distance==3 &&
        settings.dummy_bone_length==0)
    bones,bone_error:=asset.asset_rows(&file,&types,"dynamics_bones","",Character_Bone_12)
    if !testing.expect(t,bone_error==.None && len(bones)==4) {return}
    testing.expect_value(t,bones[0],old[0].root)
    testing.expect_value(t,bones[3],old[1].end)
    colliders,collider_error:=asset.asset_rows(&file,&types,"dynamics_colliders","",Character_Collider_13)
    if !testing.expect(t,collider_error==.None && len(colliders)==1) {return}
    testing.expect(t,colliders[0].bone==old[0].root && colliders[0].kind==.Sphere &&
        colliders[0].offset==mm.Vec3{.1,.2,.3} && colliders[0].radius==.15)
    _,changed,upgrade_error=bytes(migrated,&c,steps())
    testing.expect(t,!changed && upgrade_error==.None)
}
