# Built only for `meson test`
schemas = gnome.compile_schemas(build_by_default: false, depend_files: 'test.gschema.xml')

test(
    'panel',
    executable(
        'test-panel',
        'PanelTest.vala',
        plug_files,
        config_file,
        plug_resources,
        dependencies: plug_deps,
        build_by_default: false,
    ),
    env: [
        'GSETTINGS_BACKEND=memory',
        'GSETTINGS_SCHEMA_DIR=' + meson.current_build_dir(),
        'XDG_DATA_HOME=' + meson.current_source_dir() / 'data',
    ],
    depends: schemas,
    timeout: 120,
)
