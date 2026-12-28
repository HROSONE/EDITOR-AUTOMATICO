cmake_minimum_required(VERSION 3.22)
project(motor_rapido LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -fvisibility=hidden")
add_subdirectory(${PLUGIN_ROOT} motor)
# O arquivo tem outro nome para caber no app junto com o motor comum, mas por
# dentro se apresenta com o mesmo, e é por ele que o app o encontra já aberto.
set_target_properties(whisper_flutter PROPERTIES OUTPUT_NAME whisper_rapido NO_SONAME ON)
target_link_options(whisper_flutter PRIVATE
  -Wl,-soname,libwhisper_flutter.so -Wl,-z,max-page-size=16384 -Wl,-s)
