-- Scene Bundle Instance Force-Sync for Tiled-Doriax.
-- After a .bundle file is refreshed on disk (via Tiled-Doriax -> Update or overwriting Import),
-- replaces matching instances in all open scenes in-place:
--   * All bundle-owned (matching-name) nodes are forcefully replaced with the new .bundle contents.
--   * All user-created local child entities (in_bundle == false, placed under the bundle root or
--     any bundle layer) are preserved intact and migrated to the matching named parent in the new
--     instance (falling back to the bundle root if that layer was removed in Tiled).
--   * Root placement (parent, sibling order, transform, visibility, name, onDemand) is preserved.

local M = {}

local function normPath(p)
    if type(p) ~= "string" then return "" end
    return (p:gsub("\\", "/"):gsub("^%./+", ""):gsub("/+", "/"):gsub("/+$", ""))
end

local function pathEquals(a, b)
    local na = normPath(a)
    local nb = normPath(b)
    if package.config:sub(1, 1) == "\\" then
        return na:lower() == nb:lower()
    end
    return na == nb
end

local function safeCall(callApi, action, args)
    local ok, data, msg = pcall(callApi, action, args or {})
    if not ok then
        return nil, tostring(data)
    end
    return data, msg
end

local function makeChildPath(parentPath, name, occurrence)
    local seg = (name or "") .. "#" .. tostring(occurrence)
    if parentPath == "" then
        return seg
    end
    return parentPath .. "/" .. seg
end

local function listHasComponent(compList, shortLower)
    if type(compList) ~= "table" then return false end
    for i = 1, #compList do
        local c = compList[i]
        local name = (type(c) == "table" and (c.short_name or c.name) or c)
        if type(name) == "string" then
            local lower = name:lower():gsub("%s+", "")
            if lower == shortLower or lower == shortLower .. "component" then
                return true
            end
        end
    end
    return false
end

local function buildSceneHierarchy(callApi, sceneId)
    local listData, listErr = safeCall(callApi, "list_scene_entities", { scene_id = sceneId })
    if not listData or type(listData.entities) ~= "table" then
        return nil, listErr or "failed to list scene entities"
    end

    local infoById = {}
    local childrenByParent = {}

    for i = 1, #listData.entities do
        local entry = listData.entities[i]
        local eid = entry.id
        -- Entities without Transform or Bundle cannot be part of any bundle parent/child hierarchy.
        if not entry.components or listHasComponent(entry.components, "transform") or listHasComponent(entry.components, "bundle") then
            local insp = safeCall(callApi, "inspect_entity", {
                scene_id = sceneId,
                entity_id = eid,
                include_properties = false,
            })
            if insp then
                infoById[eid] = insp
                local parentId = (insp.transform and insp.transform.parent) or 0
                if not childrenByParent[parentId] then
                    childrenByParent[parentId] = {}
                end
                childrenByParent[parentId][#childrenByParent[parentId] + 1] = eid
            end
        end
    end

    return {
        infoById = infoById,
        childrenByParent = childrenByParent,
    }
end

local function hasBundleComponent(info)
    return listHasComponent(info and info.components, "bundle")
end

--- Doriax EntityBundle::containsEntity() returns true for a bundle's own rootEntity,
--- so we check ancestors rather than rootInfo.in_bundle to detect nesting inside another bundle.
local function isNestedInAnotherBundle(rootId, hierarchy)
    local info = hierarchy.infoById[rootId]
    local visited = { [rootId] = true }
    local parentId = info and info.transform and info.transform.parent or 0
    while parentId and parentId > 0 and not visited[parentId] do
        visited[parentId] = true
        local pInfo = hierarchy.infoById[parentId]
        if not pInfo then break end
        if pInfo.in_bundle == true or hasBundleComponent(pInfo) then
            return true
        end
        parentId = pInfo.transform and pInfo.transform.parent or 0
    end
    return false
end

--- Collect all top-level user-created local child subtrees under `oldRootId`.
--- Bundle-owned members (in_bundle == true and not another nested BundleComponent root) are
--- traversed so local children attached under layers (e.g. Map/Ground/Player) are also preserved
--- and migrated back to the same named parent.
local function collectLocalChildren(oldRootId, hierarchy)
    local preserved = {}

    local function isOwnBundleMember(info)
        return info ~= nil and info.in_bundle == true and not hasBundleComponent(info)
    end

    local function walk(parentId, parentPath)
        local children = hierarchy.childrenByParent[parentId]
        if not children or #children == 0 then
            return
        end

        -- Assign deterministic occurrence-qualified paths to bundle-owned siblings first.
        local nameCounts = {}
        local bundlePathAt = {}
        for i = 1, #children do
            local cid = children[i]
            local info = hierarchy.infoById[cid]
            if isOwnBundleMember(info) then
                local cname = info.name or ""
                local occ = (nameCounts[cname] or 0) + 1
                nameCounts[cname] = occ
                bundlePathAt[i] = makeChildPath(parentPath, cname, occ)
            end
        end

        for i = 1, #children do
            local cid = children[i]
            local info = hierarchy.infoById[cid]
            if info then
                if not isOwnBundleMember(info) then
                    -- Find nearest previous/next bundle siblings to preserve draw-order placement.
                    local prevBundlePath = nil
                    for p = i - 1, 1, -1 do
                        if bundlePathAt[p] then
                            prevBundlePath = bundlePathAt[p]
                            break
                        end
                    end
                    local nextBundlePath = nil
                    for n = i + 1, #children do
                        if bundlePathAt[n] then
                            nextBundlePath = bundlePathAt[n]
                            break
                        end
                    end

                    local tf = info.transform
                    preserved[#preserved + 1] = {
                        id = cid,
                        name = info.name or tostring(cid),
                        parentPath = parentPath,
                        anchorPrevBundlePath = prevBundlePath,
                        anchorNextBundlePath = nextBundlePath,
                        localTransform = tf and {
                            position = tf.position,
                            rotation = tf.rotation,
                            scale = tf.scale,
                        } or nil,
                    }
                    -- Do not recurse into local entity's own children; reparenting moves its whole subtree intact.
                else
                    walk(cid, bundlePathAt[i])
                end
            end
        end
    end

    walk(oldRootId, "")
    return preserved
end

--- Index newly imported bundle member entities by occurrence-qualified relative path.
local function indexNewInstance(callApi, sceneId, newRootId, importedIds)
    local infoById = {}
    local childrenByParent = {}

    for i = 1, #(importedIds or {}) do
        local eid = importedIds[i]
        local insp = safeCall(callApi, "inspect_entity", {
            scene_id = sceneId,
            entity_id = eid,
            include_properties = false,
        })
        if insp then
            infoById[eid] = insp
            -- Only entities with Transform participate in parent-child hierarchy paths
            -- (e.g. SpriteAnimation action entities have no Transform and target their sprite via ActionComponent.target).
            if insp.transform then
                local parentId = insp.transform.parent or newRootId
                if not childrenByParent[parentId] then
                    childrenByParent[parentId] = {}
                end
                childrenByParent[parentId][#childrenByParent[parentId] + 1] = eid
            end
        end
    end

    local pathToId = { [""] = newRootId }
    local function walk(parentId, parentPath)
        local children = childrenByParent[parentId]
        if not children then return end
        local nameCounts = {}
        for i = 1, #children do
            local cid = children[i]
            local info = infoById[cid]
            local cname = (info and info.name) or ""
            local occ = (nameCounts[cname] or 0) + 1
            nameCounts[cname] = occ
            local p = makeChildPath(parentPath, cname, occ)
            pathToId[p] = cid
            walk(cid, p)
        end
    end
    walk(newRootId, "")

    return pathToId
end

--- Lightweight guard against Doriax serving a stale dirty in-memory bundle (bundle.isModified == true).
local function verifyFreshImport(callApi, sceneId, importedIds, pathToId, syncSignature)
    if not syncSignature then
        return true
    end
    if syncSignature.nodeCount ~= nil and #(importedIds or {}) ~= syncSignature.nodeCount then
        return false, string.format("expected %d bundle entities, engine loaded %d", syncSignature.nodeCount, #(importedIds or {}))
    end
    if type(syncSignature.tileCountsByPath) == "table" then
        for path, expectedTiles in pairs(syncSignature.tileCountsByPath) do
            local eid = pathToId[path]
            if not eid then
                return false, "missing expected tilemap node '" .. path .. "'"
            end
            local comp = safeCall(callApi, "inspect_component", {
                scene_id = sceneId,
                entity_id = eid,
                component = "tilemap",
            })
            local actTiles = comp and comp.properties and comp.properties.numTiles and comp.properties.numTiles.value
            if actTiles ~= nil and actTiles ~= expectedTiles then
                return false, string.format("tilemap '%s' has %d tiles instead of %d", path, actTiles, expectedTiles)
            end
        end
    end
    return true
end

local function applyTransform(callApi, sceneId, entityId, tf)
    if not tf or (not tf.position and not tf.rotation and not tf.scale) then
        return
    end
    local args = { scene_id = sceneId, entity_id = entityId }
    if tf.position then
        args.position = {
            x = tf.position.x or 0,
            y = tf.position.y or 0,
            z = tf.position.z or 0,
        }
    end
    if tf.rotation then
        args.rotation = {
            w = tf.rotation.w or 1,
            x = tf.rotation.x or 0,
            y = tf.rotation.y or 0,
            z = tf.rotation.z or 0,
        }
    end
    if tf.scale then
        args.scale = {
            x = tf.scale.x or 1,
            y = tf.scale.y or 1,
            z = tf.scale.z or 1,
        }
    end
    safeCall(callApi, "set_entity_transform", args)
end

--- Force-sync all open scenes' instances of `bundleRelPath` after overwriting the .bundle on disk.
---@param callApi function  Editor.call-compatible function(actionName, argsTable) -> data, msg
---@param params table {
---   bundleRelPath: string,
---   syncSignature?: table
--- }
---@return table report {
---   found: number,
---   replaced: number,
---   preservedLocals: number,
---   skipped: table[], -- { sceneId, sceneName, entityId, entityName, reason }
---   warnings: string[]
--- }
function M.syncBundleInstances(callApi, params)
    local report = {
        found = 0,
        replaced = 0,
        preservedLocals = 0,
        skipped = {},
        warnings = {},
    }

    if type(callApi) ~= "function" or not params or not params.bundleRelPath or params.bundleRelPath == "" then
        return report
    end

    local targetBundle = normPath(params.bundleRelPath)
    local syncSignature = params.syncSignature

    local summary, sumErr = safeCall(callApi, "get_project_summary", {})
    if not summary or type(summary.scenes) ~= "table" then
        if sumErr then report.warnings[#report.warnings + 1] = "get_project_summary failed: " .. tostring(sumErr) end
        return report
    end

    for sIdx = 1, #summary.scenes do
        local sc = summary.scenes[sIdx]
        if sc.opened then
            local sceneId = sc.id
            local sceneName = sc.name or tostring(sceneId)

            local qData = safeCall(callApi, "query_entities", {
                scene_id = sceneId,
                components = { "bundle" },
                fields = { "bundle.path", "bundle.onDemand" },
            })

            local matchingRoots = {}
            if qData and type(qData.entity_ids) == "table" then
                local paths = qData.fields and qData.fields["bundle.path"] and qData.fields["bundle.path"].values or {}
                local onDemands = qData.fields and qData.fields["bundle.onDemand"] and qData.fields["bundle.onDemand"].values or {}
                for i = 1, #qData.entity_ids do
                    if pathEquals(paths[i], targetBundle) then
                        matchingRoots[#matchingRoots + 1] = {
                            id = qData.entity_ids[i],
                            onDemand = (onDemands[i] == true),
                        }
                    end
                end
            end

            if #matchingRoots > 0 then
                report.found = report.found + #matchingRoots
                local hierarchy, hErr = buildSceneHierarchy(callApi, sceneId)
                if not hierarchy then
                    for i = 1, #matchingRoots do
                        report.skipped[#report.skipped + 1] = {
                            sceneId = sceneId,
                            sceneName = sceneName,
                            entityId = matchingRoots[i].id,
                            entityName = tostring(matchingRoots[i].id),
                            reason = "failed to inspect scene hierarchy (" .. tostring(hErr) .. ")",
                        }
                    end
                else
                    for i = 1, #matchingRoots do
                        local rootId = matchingRoots[i].id
                        local onDemand = matchingRoots[i].onDemand
                        local rootInfo = hierarchy.infoById[rootId]
                        local rootName = (rootInfo and rootInfo.name) or tostring(rootId)

                        if not rootInfo then
                            report.skipped[#report.skipped + 1] = {
                                sceneId = sceneId,
                                sceneName = sceneName,
                                entityId = rootId,
                                entityName = rootName,
                                reason = "could not inspect bundle root entity",
                            }
                        elseif isNestedInAnotherBundle(rootId, hierarchy) then
                            report.skipped[#report.skipped + 1] = {
                                sceneId = sceneId,
                                sceneName = sceneName,
                                entityId = rootId,
                                entityName = rootName,
                                reason = "instance is nested inside another parent bundle",
                            }
                        else
                            local tf = rootInfo.transform
                            local parentId = tf and tf.parent or 0
                            local visible = not (tf and tf.visible == false)
                            local localChildren = collectLocalChildren(rootId, hierarchy)

                            local importArgs = {
                                scene_id = sceneId,
                                bundle_path = targetBundle,
                            }
                            if parentId and parentId > 0 then
                                importArgs.parent_id = parentId
                            end

                            local impData, impErr = safeCall(callApi, "import_bundle_instance", importArgs)
                            if not impData or not impData.instance_root_id then
                                report.skipped[#report.skipped + 1] = {
                                    sceneId = sceneId,
                                    sceneName = sceneName,
                                    entityId = rootId,
                                    entityName = rootName,
                                    reason = "failed to instantiate updated bundle (" .. tostring(impErr) .. ")",
                                }
                            else
                                local newRootId = impData.instance_root_id
                                local newPathToId = indexNewInstance(callApi, sceneId, newRootId, impData.imported_entities)

                                local okFresh, freshReason = verifyFreshImport(callApi, sceneId, impData.imported_entities, newPathToId, syncSignature)
                                if not okFresh then
                                    safeCall(callApi, "delete_entity", { scene_id = sceneId, entity_id = newRootId })
                                    report.skipped[#report.skipped + 1] = {
                                        sceneId = sceneId,
                                        sceneName = sceneName,
                                        entityId = rootId,
                                        entityName = rootName,
                                        reason = "editor has unsaved in-memory bundle edits (" .. tostring(freshReason) .. "); reopen scene to reload from disk",
                                    }
                                else
                                    -- Place immediately after oldRoot to keep exact sibling draw order.
                                    safeCall(callApi, "move_entity_order", {
                                        scene_id = sceneId,
                                        entity_id = newRootId,
                                        target_id = rootId,
                                        insertion = "after",
                                    })

                                    applyTransform(callApi, sceneId, newRootId, tf)

                                    if not visible then
                                        safeCall(callApi, "set_component_property", {
                                            scene_id = sceneId,
                                            entity_id = newRootId,
                                            component = "transform",
                                            property = "visible",
                                            value = false,
                                        })
                                    end

                                    if onDemand then
                                        safeCall(callApi, "set_component_property", {
                                            scene_id = sceneId,
                                            entity_id = newRootId,
                                            component = "bundle",
                                            property = "onDemand",
                                            value = true,
                                        })
                                    end

                                    -- Migrate every user-created local child subtree into its matching named parent.
                                    local lastMigratedAfterAnchor = {}
                                    local migrationFailed = false
                                    for cIdx = 1, #localChildren do
                                        local lc = localChildren[cIdx]
                                        local targetParentId = newPathToId[lc.parentPath]
                                        local fellBackToRoot = false
                                        if not targetParentId then
                                            targetParentId = newRootId
                                            fellBackToRoot = true
                                            report.warnings[#report.warnings + 1] = string.format(
                                                "Parent '%s' no longer exists in updated '%s'; preserved local entity '%s' under bundle root '%s'.",
                                                lc.parentPath, targetBundle, lc.name, rootName
                                            )
                                        end

                                        local repOk, repErr = safeCall(callApi, "reparent_entity", {
                                            scene_id = sceneId,
                                            entity_id = lc.id,
                                            parent_id = targetParentId,
                                        })
                                        if not repOk then
                                            migrationFailed = true
                                            report.warnings[#report.warnings + 1] = string.format(
                                                "Failed to migrate local entity '%s' (%s); kept old instance '%s' intact to prevent data loss.",
                                                lc.name, tostring(repErr), rootName
                                            )
                                            break
                                        end

                                        if not fellBackToRoot then
                                            local anchorKey = tostring(targetParentId) .. "|" .. tostring(lc.anchorPrevBundlePath or "")
                                            local prevMoved = lastMigratedAfterAnchor[anchorKey]
                                            local prevBundleId = lc.anchorPrevBundlePath and newPathToId[lc.anchorPrevBundlePath]
                                            local nextBundleId = lc.anchorNextBundlePath and newPathToId[lc.anchorNextBundlePath]

                                            if prevMoved then
                                                safeCall(callApi, "move_entity_order", {
                                                    scene_id = sceneId,
                                                    entity_id = lc.id,
                                                    target_id = prevMoved,
                                                    insertion = "after",
                                                })
                                            elseif prevBundleId then
                                                safeCall(callApi, "move_entity_order", {
                                                    scene_id = sceneId,
                                                    entity_id = lc.id,
                                                    target_id = prevBundleId,
                                                    insertion = "after",
                                                })
                                            elseif nextBundleId then
                                                safeCall(callApi, "move_entity_order", {
                                                    scene_id = sceneId,
                                                    entity_id = lc.id,
                                                    target_id = nextBundleId,
                                                    insertion = "before",
                                                })
                                            end
                                            lastMigratedAfterAnchor[anchorKey] = lc.id
                                        end

                                        applyTransform(callApi, sceneId, lc.id, lc.localTransform)
                                        report.preservedLocals = report.preservedLocals + 1
                                    end

                                    if migrationFailed then
                                        report.skipped[#report.skipped + 1] = {
                                            sceneId = sceneId,
                                            sceneName = sceneName,
                                            entityId = rootId,
                                            entityName = rootName,
                                            reason = "aborted replacing old instance because a local child could not be migrated",
                                        }
                                    else
                                        -- Delete old instance (all user local children have been safely moved out).
                                        safeCall(callApi, "delete_entity", {
                                            scene_id = sceneId,
                                            entity_id = rootId,
                                        })

                                        safeCall(callApi, "rename_entity", {
                                            scene_id = sceneId,
                                            entity_id = newRootId,
                                            new_name = rootName,
                                        })

                                        report.replaced = report.replaced + 1
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    return report
end

return M
