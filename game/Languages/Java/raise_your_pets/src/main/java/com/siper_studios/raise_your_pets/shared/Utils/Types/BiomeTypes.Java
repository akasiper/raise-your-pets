package com.siper_studios.raise_your_pets.shared.Utils.Types;

import java.util.Map;

// BiomeMapper Types
public interface BiomeMapper {
    BiomePresets getBiomePresets();
    Map<String, Map<String, String>> getBiomeCategories();
    Map<Integer, Map<Integer, String>> getCurrentBiomeMap();
    Integer getCurrentRegionCountX();
    Integer getCurrentRegionCountZ();
    
    // Biome Distribution Methods
    Map<Integer, Map<Integer, String>> GenerateBiomeMap(int regionCountX, int regionCountZ);
    Map<Integer, Map<Integer, String>> GenerateGridBiomeMap(int regionCountX, int regionCountZ);
    Map<Integer, Map<Integer, String>> GenerateClimateBasedMap(int regionCountX, int regionCountZ);
    
    // Biome Query Methods
    String GetBiomeForPosition(int x, int z, int worldSizeX, int worldSizeZ, int regionCountX, int regionCountZ);
    String GetBlendedBiomeForPosition(int x, int z, int worldSizeX, int worldSizeZ, int regionCountX, int regionCountZ);
    
    // Utility Methods
    long GetSeed();
    void ClearCache();
}

// Enhanced BiomeNoiseSettings type with cave and below-surface parameters
public interface BiomeNoiseSettings {
    // Surface terrain parameters
    int getFbmOctaves();
    double getFbmPersistence();
    double getFbmLacunarity();
    double getFbmScale();
    double getFbmHeightMult();
    double getSimplexScale();
    double getSimplexHeight();
    double getSurgeScale();
    double getSurgeHeight();
    int getErosionIterations();
    double getErosionStrength();
    double getErosionRadius();
    double getFbmIntensity();
    double getSimplexIntensity();
    double getSurgeIntensity();
    double getErosionIntensity();
    
    // Below-surface parameters (optional)
    Integer getBelowSurfaceOctaves();
    Double getBelowSurfacePersistence();
    Double getBelowSurfaceLacunarity();
    Double getBelowSurfaceScale();
    Double getBelowSurfaceHeightMult();
    Double getBelowSurfaceIntensity();
    
    // Cave parameters (optional)
    Double getCaveNoiseScale();
    Double getCaveThreshold();
    Double getWormRadius();
    Double getCaveDensity();
}

public interface BiomePresets {
    String getName();
    BiomeNoiseSettings getNoiseSettings();
}

public interface BiomeCollection extends Map<String, BiomePresets> {}