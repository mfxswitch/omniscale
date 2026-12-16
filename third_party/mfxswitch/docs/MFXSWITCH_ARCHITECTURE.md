# MFXSwitch architecture

## Runtime SDK with a provider

```mermaid
flowchart TB
  subgraph exe["Game executable"]
    G["Game renderer"]
    R["MFXSwitch Runtime · static"]
    G -. Model selection .-> R
  end
  R -. Loads and configures .-> P["Provider dylib"]
  G -->|MetalFX calls| P
  P -->|Fallback| S["System MetalFX"]
  G -->|No provider| S
  style R fill:#DCEBFF,stroke:#3673B9,color:#143969
  style P fill:#D9F4E9,stroke:#27856B,color:#114D41
```

The modeless Runtime SDK loads the player’s default provider and forwards the game’s model selections. The provider installs the MetalFX hooks and handles supported calls. Without a compatible provider, the game uses system MetalFX.

## Runtime SDK with bundled models only

```mermaid
flowchart TB
  subgraph exe["Game executable"]
    G["Game renderer"]
    R["MFXSwitch Runtime · static"]
    G -->|MetalFX calls| R
    R --> B["Bundled models"]
  end
  R --> S["System MetalFX"]
  style R fill:#DCEBFF,stroke:#3673B9,color:#143969
  style B fill:#FFF0CB,stroke:#AB7419,color:#673D06
```

The runtime routes MetalFX upscaling calls to the game’s default bundled model unless the player chooses another bundled model or system MetalFX. No external provider loads. This is how MFXSwitch works on iOS.

## Runtime SDK with bundled models and a provider

```mermaid
flowchart TB
  subgraph exe["Game executable"]
    G["Game renderer"]
    R["MFXSwitch Runtime · static"]
    G -->|MetalFX calls| R
    R --> B["Bundled models"]
  end
  R --> P["Provider dylib"]
  R --> S["System MetalFX"]
  style R fill:#DCEBFF,stroke:#3673B9,color:#143969
  style B fill:#FFF0CB,stroke:#AB7419,color:#673D06
  style P fill:#D9F4E9,stroke:#27856B,color:#114D41
```

MFXSwitch Default follows the provider’s upscaling selection. If no compatible upscaling provider is available, the runtime uses the game’s bundled default.

## Launcher injection with a provider

```mermaid
flowchart TB
  L["Launcher"]
  subgraph proc["Game process"]
    G["Game renderer"]
    R["Modeless launcher dylib"]
    R -. loads .-> P["Provider dylib"]
    G -->|MetalFX calls| P
    P -->|Fallback| S["System MetalFX"]
    G -->|No provider| S
  end
  L -. injects at launch .-> R
  style R fill:#DCEBFF,stroke:#3673B9,color:#143969
  style P fill:#D9F4E9,stroke:#27856B,color:#114D41
```

The modeless launcher loads the player’s default provider inside the game. The provider installs the hooks and handles supported MetalFX calls. Without a provider the game continues using system MetalFX. Launchers that resolve the provider path themselves can inject the provider directly and skip the loader.

## Launcher with bundled models and a Windows game

```mermaid
flowchart TB
  L["Launcher"]
  subgraph proc["Game process"]
    G["Windows game"]
    T["D3DMetal or DXMT"]
    subgraph lib["Launcher’s runtime dylib"]
      R["MFXSwitch Runtime"]
      R --> B["Bundled models"]
    end
    G -->|DLSS calls| T
    T -->|MetalFX calls| R
    R --> P["Provider dylib"]
    R --> S["System MetalFX"]
  end
  L -. enables at launch .-> R
  style R fill:#DCEBFF,stroke:#3673B9,color:#143969
  style B fill:#FFF0CB,stroke:#AB7419,color:#673D06
  style P fill:#D9F4E9,stroke:#27856B,color:#114D41
```

The launcher loads its bundled runtime into the game process. When the player enables DLSS, D3DMetal or DXMT translates the game’s upscaling calls to MetalFX. The runtime follows the provider’s upscaling selection when available. Otherwise, it uses the launcher’s preferred bundled model or system MetalFX, depending on the launcher’s settings.
