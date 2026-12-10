use super::page::{make_fonts,text_width,utf16,Canvas,Face,Fonts,Geometry,Rect};
use super::*;
use lopdf::{dictionary,Object,Stream};

pub(crate) struct ReadingRun {
    pub text:String, pub size:f64, pub bold:bool, pub italic:bool, pub code:bool,
}
impl ReadingRun {
    pub(crate) fn body(text:String)->Self {Self{text,size:12.,bold:false,italic:false,code:false}}
    fn face(&self)->Face {
        match (self.code,self.bold,self.italic) {
            (true,_,_)=>Face::Code,(_,true,true)=>Face::BoldItalic,(_,true,_)=>Face::Bold,
            (_,_,true)=>Face::Italic,_=>Face::Regular,
        }
    }
}

pub(crate) enum ReadingBlock {
    Text(String),
    Rich(Vec<ReadingRun>),
    Image(image::DynamicImage),
    ImagePage(image::DynamicImage),
    Break,
}

struct Book {
    pdf:Document, tree:ObjectId, catalog:ObjectId, fonts:Fonts, pages:Vec<ObjectId>,
    canvas:Canvas, width:f64, height:f64, y:f64, ink:bool,
    headings:Vec<(String,usize)>,
}

impl Book {
    fn new(landscape:bool)->Result<Self> {
        let mut pdf=Document::with_version("1.7");
        let tree=pdf.add_object(dictionary!{"Type"=>"Pages","Kids"=>Vec::<Object>::new(),"Count"=>0});
        let catalog=pdf.add_object(dictionary!{"Type"=>"Catalog","Pages"=>tree});
        pdf.trailer.set("Root",catalog);
        let fonts=make_fonts(&mut pdf)?;
        let (width,height)=if landscape {(842.,595.)}else{(595.,842.)};
        Ok(Self{pdf,tree,catalog,fonts,pages:vec![],canvas:Canvas::new(),width,height,y:height-42.,ink:false,headings:vec![]})
    }
    fn end_page(&mut self)->Result<()> {
        if !self.ink {return Ok(());}
        ensure!(self.pages.len()<10_000,"document exceeds 10,000 reading pages");
        let empty=self.pdf.add_object(Stream::new(dictionary!{},vec![]));
        let rect=Rect::new(0.,0.,self.width,self.height);
        let id=self.pdf.add_object(dictionary!{"Type"=>"Page","Parent"=>self.tree,"MediaBox"=>rect.array(),"Resources"=>dictionary!{},"Contents"=>empty});
        let g=Geometry::read(&self.pdf,id)?;
        let canvas=std::mem::replace(&mut self.canvas,Canvas::new());
        let form=canvas.form(&mut self.pdf,&g,&self.fonts,rect)?;
        // New reading pages own their content and fonts directly so standalone PDF text
        // extractors can index them even when a native rendering component is unavailable.
        let stream=self.pdf.get_object_mut(form)?.as_stream_mut()?;
        let resources=stream.dict.remove(b"Resources").context("reading page resources")?;
        for key in [b"Type".as_slice(),b"Subtype",b"BBox"] {stream.dict.remove(key);}
        let page=self.pdf.get_dictionary_mut(id)?;
        page.set("Contents",form);page.set("Resources",resources);
        self.pages.push(id);
        self.y=self.height-42.;self.ink=false;
        Ok(())
    }
    fn space(&mut self,h:f64)->Result<()> {
        if self.y-h<42. && self.ink {self.end_page()?;}
        Ok(())
    }
    fn line(&mut self,runs:&mut Vec<(Face,f64,String,f64)>,height:f64)->Result<()> {
        self.space(height+3.)?;
        let y=self.y-height*0.82;
        let mut x=42.;
        for (face,size,text,w) in runs.drain(..) {
            self.canvas.styled_text(x,y,size,&text,face);
            if !text.trim().is_empty() {self.ink=true;}
            x+=w;
        }
        self.y-=height+3.;
        Ok(())
    }
    fn paragraph(&mut self,runs:&[ReadingRun])->Result<()> {
        let limit=self.width-84.;
        let mut line:Vec<(Face,f64,String,f64)>=vec![];
        let mut consumed=0.;let mut size: f64=12.;
        let mut heading=String::new();
        for run in runs {
            let face=run.face();
            for word in run.text.split_inclusive(char::is_whitespace) {
                let word_width=text_width(word.trim_end(),run.size,face);
                if consumed>0. && consumed+word_width>limit && word_width<=limit {
                    self.line(&mut line,size)?;consumed=0.;size=12.;
                }
                for c in word.chars() {
                    if c=='\r' {continue;}
                    if c=='\n' {self.line(&mut line,size)?;consumed=0.;size=12.;continue;}
                    let mut buf=[0;4];
                    let glyph:&str=if c=='\t' {"    "}else{c.encode_utf8(&mut buf)};
                    let w=text_width(glyph,run.size,face);
                    if consumed>0. && consumed+w>limit {self.line(&mut line,size)?;consumed=0.;size=12.;}
                    if line.last().is_none_or(|(f,s,_,_)|*f!=face || *s!=run.size) {
                        line.push((face,run.size,String::new(),0.));
                    }
                    if let Some((_,_,s,width))=line.last_mut() {s.push_str(glyph);*width+=w;}
                    consumed+=w;size=size.max(run.size);
                }
            }
            if run.bold && run.size>=14. && heading.chars().count()<160 {
                heading.extend(run.text.chars().take(160));
            }
        }
        if !line.is_empty() {
            self.space(size+3.)?;
            if !heading.trim().is_empty() {self.headings.push((heading.trim().to_owned(),self.pages.len()));}
            self.line(&mut line,size)?;
        }
        Ok(())
    }
    fn picture(&mut self,image:&image::DynamicImage,full:bool)->Result<()> {
        let rgba=image.to_rgba8();let (w,h)=rgba.dimensions();
        ensure!(w>0 && h>0,"empty image");
        let mut rgb=Vec::with_capacity(usize::try_from(u64::from(w)*u64::from(h)*3)?);
        for p in rgba.pixels() {
            let alpha=u32::from(p[3]);
            for &v in &p.0[..3] {rgb.push(((u32::from(v)*alpha+255*(255-alpha)+127)/255) as u8);}
        }
        let mut stream=Stream::new(dictionary!{"Type"=>"XObject","Subtype"=>"Image","Width"=>i64::from(w),"Height"=>i64::from(h),"ColorSpace"=>"DeviceRGB","BitsPerComponent"=>8},rgb);
        stream.compress()?;let id=self.pdf.add_object(stream);
        if full {self.end_page()?;}
        let (max_w,max_h)=if full {(self.width,self.height)}else{(self.width-84.,if self.width>self.height {300.}else{620.})};
        let mut ratio=(max_w/f64::from(w)).min(max_h/f64::from(h));
        if !full {ratio=ratio.min(1.);}
        let (pw,ph)=(ratio*f64::from(w),ratio*f64::from(h));
        if !full {self.space(ph+4.)?;}
        let (x,y)=if full {((self.width-pw)/2.,(self.height-ph)/2.)}else{(42.,self.y-ph)};
        self.canvas.image(id,Rect::new(x,y,x+pw,y+ph));self.ink=true;
        if full {self.end_page()?;}else{self.y=y-4.;}
        Ok(())
    }
    fn finish(mut self,out:&Path)->Result<()> {
        self.end_page()?;
        ensure!(!self.pages.is_empty(),"document contains no readable text or images");
        if !self.headings.is_empty() {
            let root=self.pdf.new_object_id();
            let ids:Vec<_>=(0..self.headings.len()).map(|_|self.pdf.new_object_id()).collect();
            for (i,(title,page)) in self.headings.iter().enumerate() {
                let mut bookmark=dictionary!{"Title"=>utf16(title,true),"Parent"=>root,
                    "Dest"=>vec![Object::Reference(self.pages[*page]),Object::Name(b"Fit".to_vec())]};
                if i>0 {bookmark.set("Prev",ids[i-1]);}
                if i+1<ids.len() {bookmark.set("Next",ids[i+1]);}
                self.pdf.objects.insert(ids[i],Object::Dictionary(bookmark));
            }
            let outline=dictionary!{"Type"=>"Outlines","First"=>ids[0],"Last"=>ids[ids.len()-1],"Count"=>ids.len() as i64};
            self.pdf.objects.insert(root,Object::Dictionary(outline));
            self.pdf.get_dictionary_mut(self.catalog)?.set("Outlines",root);
        }
        let pages=self.pdf.get_dictionary_mut(self.tree)?;
        pages.set("Count",self.pages.len() as i64);
        pages.set("Kids",self.pages.into_iter().map(Object::Reference).collect::<Vec<_>>());
        self.pdf.prune_objects();self.pdf.compress();self.pdf.save(out)?;
        Ok(())
    }
}

pub(crate) fn write_quickstart(out:&Path,pages:&[(&str,&str)])->Result<()> {
    let palette=crate::tokens::theme_palette(crate::models::ThemePreset::LightWhite);
    let mut book=Book::new(false)?;
    for &(heading,body) in pages {
        let canvas=&mut book.canvas;
        canvas.color(super::page::rgb(palette.reader_paper_background),false);
        canvas.rect(Rect::new(0.,0.,595.,842.),"f");
        let heading_ink=super::page::rgb(palette.reader_paper_ink);
        canvas.color(heading_ink,false);
        canvas.color(heading_ink,true);
        canvas.styled_text(56.,756.,22.,heading,Face::Bold);
        canvas.color(super::page::rgb(palette.secondary_text),false);
        let mut y=686.;
        let mut line=String::new();
        let mut width=0.;
        for ch in body.chars() {
            let mut buffer=[0;4];
            let advance=text_width(ch.encode_utf8(&mut buffer),14.,Face::Regular);
            if width+advance>480. && !line.is_empty(){
                canvas.styled_text(56.,y,14.,&line,Face::Regular);
                line.clear();width=0.;y-=18.;
            }
            line.push(ch);
            width+=advance;
        }
        if !line.is_empty(){canvas.styled_text(56.,y,14.,&line,Face::Regular);}
        book.ink=true;
        book.end_page()?;
    }
    book.finish(out)
}

pub(crate) fn write_reading_blocks(out:&Path,blocks:&[ReadingBlock],landscape:bool)->Result<()> {
    let mut book=Book::new(landscape)?;
    for block in blocks {
        match block {
            ReadingBlock::Break=>book.end_page()?,
            ReadingBlock::Text(s)=>book.paragraph(&[ReadingRun::body(s.clone())])?,
            ReadingBlock::Rich(runs)=>book.paragraph(runs)?,
            ReadingBlock::Image(image)=>book.picture(image,false)?,
            ReadingBlock::ImagePage(image)=>book.picture(image,true)?,
        }
    }
    book.finish(out)
}

pub(crate) fn write_reading_pdf(out:&Path,sections:&[String],image:Option<image::DynamicImage>,landscape:bool)->Result<()> {
    let mut book=Book::new(landscape)?;
    if let Some(image)=image {book.picture(&image,true)?;}
    else {for section in sections {book.paragraph(&[ReadingRun::body(section.clone())])?;book.end_page()?;}}
    book.finish(out)
}
