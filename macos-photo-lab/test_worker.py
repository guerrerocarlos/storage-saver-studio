"""Small deterministic checks for portable adjustment math (run in RAW venv)."""
import sys,unittest,tempfile,json
from pathlib import Path
import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from benchmark_learned_raw_style import live_light,hdr_pixels,apply_block,detail_rgb,gainmap_options,tone_knots,fit_photo_dimensions
from benchmark_manual_slider_look import color
from refine_raw_style_chroma import to_oklab
import worker

class PhotoLabTests(unittest.TestCase):
    def setUp(self):
        self.settings=dict(saturation=.048,vibrance=.208,exposure=0,contrast=0,
            highlights=0,shadows=0,warmth=0,tint=0,hdr=1)
        self.raw=np.array([[[.25,.14,.10],[.10,.15,.28]],[[.8,.8,.8],[.03,.03,.03]]],np.float32)
    def test_preview_matches_export_pipeline(self):
        p=worker.preset(self.settings)
        baseline=apply_block(self.raw,worker.base)
        preview=color(live_light(baseline,p['live_light']),p['slider_approximation'])
        np.testing.assert_allclose(preview,apply_block(self.raw,p),atol=1e-6)
    def test_stronger_color(self):
        a=apply_block(self.raw,worker.preset(self.settings))
        self.settings.update(saturation=.4,vibrance=.78)
        b=apply_block(self.raw,worker.preset(self.settings))
        la,lb=to_oklab(a),to_oklab(b)
        self.assertGreater(np.linalg.norm(lb[0,:,1:]),np.linalg.norm(la[0,:,1:]))
    def test_hdr_strength(self):
        p=worker.preset(self.settings)
        styled=apply_block(self.raw,p)
        a,peak1=hdr_pixels(self.raw,styled,.1)
        b,peak2=hdr_pixels(self.raw,styled,1.)
        self.assertGreater(peak2,peak1)
        self.assertTrue(np.isfinite(b).all())
        self.assertLessEqual(peak2,4.)

    def test_advanced_default_matches_basic(self):
        p=worker.preset(self.settings,dict(tone_strength=1,color_strength=1,residual_limit=.18))
        np.testing.assert_allclose(apply_block(self.raw,p),apply_block(self.raw,worker.preset(self.settings)),atol=1e-6)
    def test_exact_baseline_and_hue_controls(self):
        a=worker.preset(self.settings)
        b=worker.preset(self.settings,dict(tone_in=worker.base["tone_in"],tone_out=[v*.7 for v in worker.base["tone_out"]],
            coefficients=[[0.,0.,0.]]*13,hue_adjustments=dict(saturation=[.2]*12,luminance=[.01]*12,shift=[5]*12)))
        self.assertFalse(np.allclose(apply_block(self.raw,a),apply_block(self.raw,b)))
        with self.assertRaises(ValueError):
            worker.preset(self.settings,dict(tone_in=[0,.8,.6],tone_out=[0,.8,.9]))
    def test_hdr_map_options_and_details(self):
        p=worker.preset(self.settings,dict(hdr_options=dict(headroom=2,scene_scale=3,threshold=.4,transition=.6,
            map_scale=2,map_quality=75,map_gamma=1.2,multi_channel=1,encoder_preset=0,display_nits=406)))
        self.assertEqual(gainmap_options(p),["-s","2","-Q","75","-G","1.2","-M","1","-D","0","-L","406"])
        pixels,peak=hdr_pixels(self.raw,apply_block(self.raw,p),1,p["hdr_options"])
        self.assertLessEqual(peak,2)
        rgb=apply_block(self.raw,p)
        self.assertFalse(np.allclose(detail_rgb(rgb,{"sharpen":.5}),rgb))

    def test_default_profile_is_unlearned(self):
        p=worker.preset(self.settings,{"baseline_profile":"default"})
        self.assertEqual(p["tone_in"],p["tone_out"])
        self.assertEqual(p["color_coefficients"],[[0.,0.,0.]]*13)
        self.assertNotEqual(p["tone_out"],worker.base["tone_out"])
    def test_bezier_handles_affect_pipeline(self):
        x=[0.,.5,1.];y=[0.,.5,1.]
        linear=[[1/3,1/6,2/3,1/3],[1/3,2/3,2/3,5/6]]
        p=worker.preset(self.settings,{"tone_in":x,"tone_out":y,"tone_bezier":linear})
        knots,values=tone_knots(p)
        np.testing.assert_allclose(knots,values,atol=1e-10)
        changed=[[.2,.45,.7,.5],linear[1]]
        q=worker.preset(self.settings,{"tone_in":x,"tone_out":y,"tone_bezier":changed})
        self.assertFalse(np.allclose(apply_block(self.raw,p),apply_block(self.raw,q)))
        self.assertTrue(np.all(np.diff(tone_knots(q)[0])>0))
        with self.assertRaises(ValueError):worker.preset(self.settings,{"tone_in":x,"tone_out":y,"tone_bezier":[[.8,0,.2,1],linear[1]]})

    def test_custom_fit_box(self):
        self.assertEqual(fit_photo_dimensions(6720,4480,3840),(3840,2560))
        self.assertEqual(fit_photo_dimensions(6720,4480,3840,{"target_width":2000,"target_height":1000}),(1500,1000))
        self.assertEqual(fit_photo_dimensions(6720,4480,3840,{"target_width":9000,"target_height":9000}),(6720,4480))
        self.assertEqual(fit_photo_dimensions(4480,6720,3840),(2560,3840))

    def test_codec_options(self):
        from benchmark_learned_raw_style import HEIC_PRESETS,HEIC_TUNES,heic_options,jpeg_options
        self.assertEqual(jpeg_options({"jpeg_optimize":False,"jpeg_progressive":True,"jpeg_subsampling":1}),
                         {"optimize":False,"progressive":True,"subsampling":1})
        for preset in HEIC_PRESETS:
            params=heic_options({"heic_preset":preset,"heic_tune":"grain","heic_chroma":"422","heic_tu_depth":3,"heic_complexity":50})["enc_params"]
            self.assertEqual(params["preset"],preset)
            self.assertEqual(params["tune"],"grain")
            self.assertEqual(params["tu-intra-depth"],"3")
            self.assertEqual(params["complexity"],"50")
        for tune in HEIC_TUNES:
            self.assertEqual(heic_options({"heic_tune":tune})["enc_params"]["tune"],tune)
        self.assertEqual(heic_options({"heic_lossless":True})["enc_params"]["lossless"],"true")
        with self.assertRaises(ValueError):heic_options({"heic_preset":"unknown"})
        with self.assertRaises(ValueError):heic_options({"heic_complexity":101})
        self.assertEqual(gainmap_options({"hdr_options":{"min_content_boost":1.2,"max_content_boost":4}})[-4:],["-k","1.2","-K","4"])
        with self.assertRaises(ValueError):gainmap_options({"hdr_options":{"min_content_boost":4,"max_content_boost":1}})

    def test_encoder_only_changes_reuse_styled_pixels(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/"source.cr3";path.write_bytes(b"test")
            worker.source=path;worker.raw=np.tile(self.raw,(32,32,1))
            worker.raw_key="{}";worker.full_size=(64,64);worker.style_key=None
            worker.preview(self.settings,folder,{"output_selection":"jpeg_sdr","export_options":{"jpeg_quality":40}})
            first,styled=worker.cache,worker.styled_cache
            worker.preview(self.settings,folder,{"output_selection":"heic_sdr","export_options":{"heic_quality":40}})
            self.assertIs(worker.cache,first)
            self.assertIs(worker.styled_cache,styled)
            changed=dict(self.settings,exposure=.2)
            worker.preview(changed,folder,{"output_selection":"jpeg_sdr"})
            self.assertIs(worker.cache,first)
            self.assertIsNot(worker.styled_cache,styled)

    def test_export_accepts_explicit_source_without_preview(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as folder:
            source=Path(folder)/"source.cr3";source.write_bytes(b"test")
            with patch.object(worker,"render_selected",return_value={"verified":True}) as render:
                self.assertEqual(worker.export(self.settings,folder,path=str(source)),{"verified":True})
                self.assertEqual(render.call_args.args[0],source.resolve())

    def test_sdr_heic_preview_bit_depth(self):
        import base64
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/"source.cr3";path.write_bytes(b"test")
            worker.source=path
            worker.raw=np.tile(self.raw,(32,32,1))
            worker.raw_key="{}";worker.full_size=(64,64);worker.style_key=None
            for depth in (8,10):
                result=worker.preview(self.settings,folder,{"output_selection":"heic_sdr","export_options":{"heic_bit_depth":depth}})
                encoded=base64.b64decode(result["image"])
                image=worker.pillow_heif.open_heif(encoded,convert_hdr_to_8bit=False)
                self.assertEqual(image.info["bit_depth"],depth)
                self.assertEqual(result["sizes"]["heic_sdr"],len(encoded))
                self.assertGreaterEqual(result["ms"],result["encode_ms"])
                self.assertGreaterEqual(result["encode_ms"],0)

    def test_saved_profile_portable_selection(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/"PIPELINE_PRESET.json"
            worker.save_profile(self.settings,{"baseline_profile":"default","output_selection":"heic_pq","export_options":{"heic_quality":32,"long_edge":1920}},path,"Test")
            p=json.loads(path.read_text())
            self.assertEqual(p["output_selection"],"heic_pq")
            self.assertEqual(p["export_options"]["heic_quality"],32)
            self.assertEqual(p["tone_in"],p["tone_out"])
            self.assertEqual(p["name"],"Test")
            with self.assertRaises(FileExistsError):worker.save_profile(self.settings,{},path,"Overwrite")

if __name__=='__main__':unittest.main()
