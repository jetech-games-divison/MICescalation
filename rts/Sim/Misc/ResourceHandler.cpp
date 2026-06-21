/* This file is part of the Spring engine (GPL v2 or later), see LICENSE.html */

#include "ResourceHandler.h"
#include "ResourceMapAnalyzer.h"
#include "Map/MapInfo.h" // for the metal extractor radius
#include "Map/ReadMap.h" // for the metal map
#include "Map/MetalMap.h"

#include <cfloat>
#include <algorithm>
#include <cctype>

#include "System/Misc/TracyDefs.h"


CR_BIND(CResourceHandler, )
CR_REG_METADATA(CResourceHandler, (
	CR_IGNORED(resourceDescriptions),
	CR_IGNORED(resourceMapAnalyzers),
	CR_MEMBER(metalResourceId),
	CR_MEMBER(energyResourceId),

	CR_POSTLOAD(PostLoad)
))


static CResourceHandler instance;


CResourceHandler* CResourceHandler::GetInstance() { return &instance; }

void CResourceHandler::CreateInstance() { instance.Init(); }
void CResourceHandler::FreeInstance() { instance.Kill(); }


//////////////////////////////////////////////////////////////////////
// Construction/Destruction
//////////////////////////////////////////////////////////////////////

void CResourceHandler::AddResources() {
	resourceDescriptions.clear();
	resourceDescriptions.reserve(SResourcePack::MAX_RESOURCES);
	resourceMapAnalyzers.clear();
	resourceMapAnalyzers.reserve(SResourcePack::MAX_RESOURCES);

	// MICE (P8/D8): channel 0 is "Requisition" (uncapped), channel 1 "Money" (capped). The C++
	// field/index identity is unchanged (Requisition rides .metal/index 0, Money rides .energy/
	// index 1) — only the resolvable NAME and the uncapped flag move. GetResourceId() accepts the
	// stock "metal"/"energy" as back-compat aliases.
	CResourceDescription rMetal;
	rMetal.name = "Requisition";
	rMetal.optimum = FLT_MAX;
	rMetal.extractorRadius = mapInfo->map.extractorRadius;
	rMetal.maxWorth = mapInfo->map.maxMetal;
	rMetal.uncapped = true;
	metalResourceId = AddResource(rMetal);

	CResourceDescription rEnergy;
	rEnergy.name = "Money";
	rEnergy.optimum = FLT_MAX;
	rEnergy.extractorRadius = 0.0f;
	rEnergy.maxWorth = 0.0f;
	rEnergy.uncapped = false;
	energyResourceId = AddResource(rEnergy);
}

int CResourceHandler::AddResource(const CResourceDescription& resource)
{
	RECOIL_DETAILED_TRACY_ZONE;
	// GetResourceMapAnalyzer returns a pointer, no resizing allowed
	assert(resourceDescriptions.size() < SResourcePack::MAX_RESOURCES);

	resourceDescriptions.push_back(resource);
	resourceMapAnalyzers.emplace_back(resourceDescriptions.size() - 1);
	return (resourceDescriptions.size() - 1);
}


const CResourceDescription* CResourceHandler::GetResource(int resourceId) const
{
	RECOIL_DETAILED_TRACY_ZONE;
	if (IsValidId(resourceId))
		return &resourceDescriptions[resourceId];

	return nullptr;
}

const CResourceDescription* CResourceHandler::GetResourceByName(const std::string& resourceName) const
{
	RECOIL_DETAILED_TRACY_ZONE;
	return GetResource(GetResourceId(resourceName));
}

int CResourceHandler::GetResourceId(const std::string& resourceName) const
{
	RECOIL_DETAILED_TRACY_ZONE;
	// Exact (case-sensitive) name match first — resolves the canonical "Requisition"/"Money" and
	// any future resource by its registered name.
	const auto pred = [&](const CResourceDescription& rd) { return (resourceName == rd.name); };
	const auto iter = std::find_if(resourceDescriptions.cbegin(), resourceDescriptions.cend(), pred);
	if (iter != resourceDescriptions.cend())
		return (iter - resourceDescriptions.cbegin());

	// MICE (P8/D8): full-string, case-insensitive aliases. The renamed channels stay reachable by
	// their MICE names AND by the stock "metal"/"energy" (back-compat for base content and the
	// debug probes that call SetTeamResource(team,"metal",...)). Full-string matching is what lets
	// "Money" and "metal" coexist without the old first-char ('m') collision.
	std::string lc = resourceName;
	std::transform(lc.begin(), lc.end(), lc.begin(), [](unsigned char c) { return std::tolower(c); });
	if (lc == "requisition" || lc == "req" || lc == "metal" || lc == "m")
		return metalResourceId;
	if (lc == "money" || lc == "energy" || lc == "e")
		return energyResourceId;

	return -1;
}

const unsigned char* CResourceHandler::GetResourceMap(int resourceId) const
{
	RECOIL_DETAILED_TRACY_ZONE;
	if (resourceId == GetMetalId())
		return (metalMap.GetDistributionMap());

	return nullptr;
}

size_t CResourceHandler::GetResourceMapSize(int resourceId) const
{
	RECOIL_DETAILED_TRACY_ZONE;
	if (resourceId == GetMetalId())
		return (GetResourceMapWidth(resourceId) * GetResourceMapHeight(resourceId));

	return 0;
}

size_t CResourceHandler::GetResourceMapWidth(int resourceId) const
{
	RECOIL_DETAILED_TRACY_ZONE;
	if (resourceId == GetMetalId())
		return mapDims.hmapx;

	return 0;
}

size_t CResourceHandler::GetResourceMapHeight(int resourceId) const
{
	RECOIL_DETAILED_TRACY_ZONE;
	if (resourceId == GetMetalId())
		return mapDims.hmapy;

	return 0;
}

const CResourceMapAnalyzer* CResourceHandler::GetResourceMapAnalyzer(int resourceId)
{
	RECOIL_DETAILED_TRACY_ZONE;
	if (!IsValidId(resourceId))
		return nullptr;

	CResourceMapAnalyzer* rma = &resourceMapAnalyzers[resourceId];

	if (rma->GetNumSpots() < 0)
		rma->Init();

	return rma;
}

